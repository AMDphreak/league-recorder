// Native Cocoa + CoreGraphics + CoreText desktop host for League Recorder on macOS.
#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#include <stdint.h>
#include <stdbool.h>
#include <string.h>

typedef struct {
    uint8_t op;
    float x;
    float y;
    float w;
    float h;
    float param;
    uint8_t r;
    uint8_t g;
    uint8_t b;
    uint8_t a;
    const char *text;
    size_t textLen;
    float fontSize;
    bool bold;
    uint32_t srcW;
    uint32_t srcH;
    const uint8_t *pixels;
} LRDrawCmd;

typedef struct {
    void (*onResize)(void *ctx, float w, float h);
    void (*onPointer)(void *ctx, uint8_t phase, float x, float y, bool pressed);
    void (*onWheel)(void *ctx, float deltaY);
    void (*onKey)(void *ctx, const char *key, size_t len, bool shift, bool ctrl, bool alt);
    void (*onTick)(void *ctx, float dtMs);
    void (*onThemeChanged)(void *ctx, bool isDark);
    void (*onShutdown)(void *ctx);
    const LRDrawCmd *(*getCmds)(void *ctx, size_t *outCount);
} LRHostCallbacks;

// Must stay synced with dew.display_list.DrawOp
enum {
    LR_OP_FILL_RECT = 0,
    LR_OP_STROKE_RECT = 1,
    LR_OP_FILL_ROUNDED_RECT = 2,
    LR_OP_FILL_CIRCLE = 3,
    LR_OP_STROKE_CIRCLE = 4,
    LR_OP_LINE = 5,
    LR_OP_TEXT_RUN = 6,
    LR_OP_CLIP_PUSH = 7,
    LR_OP_CLIP_POP = 8,
    LR_OP_PATH_BEGIN = 9,
    LR_OP_PATH_MOVE_TO = 10,
    LR_OP_PATH_LINE_TO = 11,
    LR_OP_PATH_CLOSE = 12,
    LR_OP_PATH_FILL = 13,
    LR_OP_PATH_STROKE = 14,
    LR_OP_IMAGE_BLIT = 15,
};

enum {
    LR_PTR_DOWN = 0,
    LR_PTR_MOVE = 1,
    LR_PTR_UP = 2,
};

static CTFontRef makeFont(float fontSize, bool bold) {
    NSFontWeight w = bold ? NSFontWeightSemibold : NSFontWeightRegular;
    NSFont *nsFont = [NSFont systemFontOfSize:fontSize weight:w];
    return (__bridge CTFontRef)nsFont;
}

float lr_macos_measure_text(const char *text, size_t len, float fontSize, bool bold) {
    if (!text || len == 0) return 0.0f;
    @autoreleasepool {
        NSString *str = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
        if (!str) return (float)len * fontSize * 0.55f;
        CTFontRef font = makeFont(fontSize, bold);
        NSDictionary *attrs = @{ (__bridge id)kCTFontAttributeName: (__bridge id)font };
        NSAttributedString *attr = [[NSAttributedString alloc] initWithString:str attributes:attrs];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
        double width = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
        CFRelease(line);
        return (float)width + 1.0f;
    }
}

@interface LRCanvasView : NSView
@property (nonatomic, assign) void *hostCtx;
@property (nonatomic, assign) LRHostCallbacks cb;
@property (nonatomic, assign) BOOL lastDark;
@end

@implementation LRCanvasView

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    NSAppearanceName match = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[
        NSAppearanceNameAqua,
        NSAppearanceNameDarkAqua
    ]];
    BOOL isDark = [match isEqualToString:NSAppearanceNameDarkAqua];
    if (isDark != self.lastDark) {
        self.lastDark = isDark;
        if (self.cb.onThemeChanged) {
            self.cb.onThemeChanged(self.hostCtx, isDark);
        }
        [self setNeedsDisplay:YES];
    }
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    if (self.cb.onResize) {
        self.cb.onResize(self.hostCtx, (float)newSize.width, (float)newSize.height);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (!self.cb.getCmds) return;

    CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
    if (!cg) return;

    size_t count = 0;
    const LRDrawCmd *cmds = self.cb.getCmds(self.hostCtx, &count);

    CGContextSaveGState(cg);
    CGMutablePathRef activePath = NULL;
    int clipDepth = 0;

    for (size_t i = 0; i < count; i++) {
        const LRDrawCmd *c = &cmds[i];
        CGFloat r = c->r / 255.0;
        CGFloat g = c->g / 255.0;
        CGFloat b = c->b / 255.0;
        CGFloat a = c->a / 255.0;

        switch (c->op) {
            case LR_OP_FILL_RECT: {
                CGContextSetRGBFillColor(cg, r, g, b, a);
                CGContextFillRect(cg, CGRectMake(c->x, c->y, c->w, c->h));
                break;
            }
            case LR_OP_STROKE_RECT: {
                CGContextSetRGBStrokeColor(cg, r, g, b, a);
                CGContextSetLineWidth(cg, c->param > 0 ? c->param : 1.0);
                CGContextStrokeRect(cg, CGRectMake(c->x + 0.5, c->y + 0.5, fmax(0.0, c->w - 1.0), fmax(0.0, c->h - 1.0)));
                break;
            }
            case LR_OP_FILL_ROUNDED_RECT: {
                CGContextSetRGBFillColor(cg, r, g, b, a);
                CGFloat rad = fmin(c->param, fmin(c->w * 0.5, c->h * 0.5));
                CGPathRef p = CGPathCreateWithRoundedRect(CGRectMake(c->x, c->y, c->w, c->h), rad, rad, NULL);
                CGContextAddPath(cg, p);
                CGContextFillPath(cg);
                CGPathRelease(p);
                break;
            }
            case LR_OP_FILL_CIRCLE: {
                CGContextSetRGBFillColor(cg, r, g, b, a);
                CGFloat rad = c->param;
                CGContextFillEllipseInRect(cg, CGRectMake(c->x - rad, c->y - rad, rad * 2.0, rad * 2.0));
                break;
            }
            case LR_OP_STROKE_CIRCLE: {
                CGContextSetRGBStrokeColor(cg, r, g, b, a);
                CGContextSetLineWidth(cg, c->param > 0 ? c->param : 1.0);
                CGFloat rad = c->w;
                CGContextStrokeEllipseInRect(cg, CGRectMake(c->x - rad, c->y - rad, rad * 2.0, rad * 2.0));
                break;
            }
            case LR_OP_LINE: {
                CGContextSetRGBStrokeColor(cg, r, g, b, a);
                CGContextSetLineWidth(cg, c->param > 0 ? c->param : 1.0);
                CGContextSetLineCap(cg, kCGLineCapRound);
                CGContextBeginPath(cg);
                CGContextMoveToPoint(cg, c->x, c->y);
                CGContextAddLineToPoint(cg, c->w, c->h);
                CGContextStrokePath(cg);
                break;
            }
            case LR_OP_TEXT_RUN: {
                if (c->text && c->textLen > 0) {
                    NSString *str = [[NSString alloc] initWithBytes:c->text length:c->textLen encoding:NSUTF8StringEncoding];
                    if (str) {
                        NSColor *col = [NSColor colorWithSRGBRed:r green:g blue:b alpha:a];
                        CTFontRef font = makeFont(c->fontSize, c->bold);
                        NSDictionary *attrs = @{
                            (__bridge id)kCTFontAttributeName: (__bridge id)font,
                            (__bridge id)kCTForegroundColorAttributeName: (__bridge id)col.CGColor
                        };
                        NSAttributedString *attr = [[NSAttributedString alloc] initWithString:str attributes:attrs];
                        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attr);
                        CGContextSaveGState(cg);
                        CGContextSetTextMatrix(cg, CGAffineTransformMakeScale(1.0, -1.0));
                        CGContextSetTextPosition(cg, c->x, c->y);
                        CTLineDraw(line, cg);
                        CGContextRestoreGState(cg);
                        CFRelease(line);
                    }
                }
                break;
            }
            case LR_OP_CLIP_PUSH: {
                CGContextSaveGState(cg);
                clipDepth++;
                CGContextClipToRect(cg, CGRectMake(c->x, c->y, fmax(0.0, c->w), fmax(0.0, c->h)));
                break;
            }
            case LR_OP_CLIP_POP: {
                if (clipDepth > 0) {
                    CGContextRestoreGState(cg);
                    clipDepth--;
                }
                break;
            }
            case LR_OP_PATH_BEGIN: {
                if (activePath) CGPathRelease(activePath);
                activePath = CGPathCreateMutable();
                break;
            }
            case LR_OP_PATH_MOVE_TO: {
                if (activePath) CGPathMoveToPoint(activePath, NULL, c->x, c->y);
                break;
            }
            case LR_OP_PATH_LINE_TO: {
                if (activePath) CGPathAddLineToPoint(activePath, NULL, c->x, c->y);
                break;
            }
            case LR_OP_PATH_CLOSE: {
                if (activePath) CGPathCloseSubpath(activePath);
                break;
            }
            case LR_OP_PATH_FILL: {
                if (activePath) {
                    CGContextSetRGBFillColor(cg, r, g, b, a);
                    CGContextAddPath(cg, activePath);
                    CGContextFillPath(cg);
                    CGPathRelease(activePath);
                    activePath = NULL;
                }
                break;
            }
            case LR_OP_PATH_STROKE: {
                if (activePath) {
                    CGContextSetRGBStrokeColor(cg, r, g, b, a);
                    CGContextSetLineWidth(cg, c->param > 0 ? c->param : 1.0);
                    CGContextSetLineCap(cg, kCGLineCapRound);
                    CGContextSetLineJoin(cg, kCGLineJoinRound);
                    CGContextAddPath(cg, activePath);
                    CGContextStrokePath(cg);
                    CGPathRelease(activePath);
                    activePath = NULL;
                }
                break;
            }
            case LR_OP_IMAGE_BLIT: {
                if (c->pixels && c->srcW > 0 && c->srcH > 0 && c->w > 0 && c->h > 0) {
                    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                    size_t dataLen = (size_t)c->srcW * c->srcH * 4;
                    CGDataProviderRef prov = CGDataProviderCreateWithData(NULL, c->pixels, dataLen, NULL);
                    CGImageRef img = CGImageCreate(
                        c->srcW, c->srcH, 8, 32, (size_t)c->srcW * 4,
                        cs, kCGBitmapByteOrder32Big | kCGImageAlphaLast,
                        prov, NULL, true, kCGRenderingIntentDefault
                    );
                    if (img) {
                        CGContextSaveGState(cg);
                        CGContextTranslateCTM(cg, c->x, c->y + c->h);
                        CGContextScaleCTM(cg, 1.0, -1.0);
                        CGContextDrawImage(cg, CGRectMake(0, 0, c->w, c->h), img);
                        CGContextRestoreGState(cg);
                        CGImageRelease(img);
                    }
                    if (prov) CGDataProviderRelease(prov);
                    CGColorSpaceRelease(cs);
                }
                break;
            }
        }
    }

    if (activePath) CGPathRelease(activePath);
    while (clipDepth > 0) {
        CGContextRestoreGState(cg);
        clipDepth--;
    }
    CGContextRestoreGState(cg);
}

- (NSPoint)localPoint:(NSEvent *)event {
    return [self convertPoint:[event locationInWindow] fromView:nil];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self localPoint:event];
    if (self.cb.onPointer) self.cb.onPointer(self.hostCtx, LR_PTR_MOVE, (float)p.x, (float)p.y, false);
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    NSPoint p = [self localPoint:event];
    if (self.cb.onPointer) self.cb.onPointer(self.hostCtx, LR_PTR_MOVE, (float)p.x, (float)p.y, true);
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self localPoint:event];
    if (self.cb.onPointer) self.cb.onPointer(self.hostCtx, LR_PTR_DOWN, (float)p.x, (float)p.y, true);
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self localPoint:event];
    if (self.cb.onPointer) self.cb.onPointer(self.hostCtx, LR_PTR_UP, (float)p.x, (float)p.y, false);
    [self setNeedsDisplay:YES];
}

- (void)scrollWheel:(NSEvent *)event {
    if (self.cb.onWheel) {
        self.cb.onWheel(self.hostCtx, (float)(-[event scrollingDeltaY]));
        [self setNeedsDisplay:YES];
    }
}

- (void)keyDown:(NSEvent *)event {
    if (!self.cb.onKey) return;
    NSEventModifierFlags flags = [event modifierFlags];
    bool shift = (flags & NSEventModifierFlagShift) != 0;
    bool ctrl = (flags & (NSEventModifierFlagControl | NSEventModifierFlagCommand)) != 0;
    bool alt = (flags & NSEventModifierFlagOption) != 0;

    unsigned short code = [event keyCode];
    const char *mapped = NULL;
    switch (code) {
        case 51: mapped = "Backspace"; break;
        case 48: mapped = "Tab"; break;
        case 36: mapped = "Enter"; break;
        case 53: mapped = "Escape"; break;
        case 117: mapped = "Delete"; break;
        case 123: mapped = "ArrowLeft"; break;
        case 124: mapped = "ArrowRight"; break;
        case 126: mapped = "ArrowUp"; break;
        case 125: mapped = "ArrowDown"; break;
        case 115: mapped = "Home"; break;
        case 119: mapped = "End"; break;
        default: break;
    }

    if (mapped) {
        self.cb.onKey(self.hostCtx, mapped, strlen(mapped), shift, ctrl, alt);
    } else {
        NSString *chars = [event characters];
        if (chars && chars.length > 0) {
            const char *utf8 = [chars UTF8String];
            if (utf8 && utf8[0] != '\0') {
                self.cb.onKey(self.hostCtx, utf8, strlen(utf8), shift, ctrl, alt);
            }
        }
    }
    [self setNeedsDisplay:YES];
}

@end

@interface LRWindowDelegate : NSObject <NSWindowDelegate>
@property (nonatomic, assign) void *hostCtx;
@property (nonatomic, assign) LRHostCallbacks cb;
@end

@implementation LRWindowDelegate
- (void)windowWillClose:(NSNotification *)notification {
    if (self.cb.onShutdown) {
        self.cb.onShutdown(self.hostCtx);
    }
    [NSApp terminate:nil];
}
@end

int lr_macos_run(
    const char *title,
    uint32_t width,
    uint32_t height,
    void *ctx,
    LRHostCallbacks callbacks
) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];

        NSRect rect = NSMakeRect(0, 0, width, height);
        NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
            | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:rect
                                                       styleMask:style
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        [window setTitle:[NSString stringWithUTF8String:(title ? title : "League Recorder")]];
        [window setMinSize:NSMakeSize(860, 580)];
        [window setAcceptsMouseMovedEvents:YES];
        [window center];

        LRCanvasView *view = [[LRCanvasView alloc] initWithFrame:rect];
        view.hostCtx = ctx;
        view.cb = callbacks;
        NSAppearanceName match = [view.effectiveAppearance bestMatchFromAppearancesWithNames:@[
            NSAppearanceNameAqua,
            NSAppearanceNameDarkAqua
        ]];
        view.lastDark = [match isEqualToString:NSAppearanceNameDarkAqua];

        LRWindowDelegate *del = [[LRWindowDelegate alloc] init];
        del.hostCtx = ctx;
        del.cb = callbacks;
        [window setDelegate:del];
        [window setContentView:view];
        [window makeFirstResponder:view];
        [window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];

        if (callbacks.onResize) {
            callbacks.onResize(ctx, (float)width, (float)height);
        }

        [NSTimer scheduledTimerWithTimeInterval:0.05
                                        repeats:YES
                                          block:^(NSTimer * _Nonnull timer) {
            if (callbacks.onTick) {
                callbacks.onTick(ctx, 50.0f);
            }
            [view setNeedsDisplay:YES];
        }];

        [NSApp run];
        return 0;
    }
}
