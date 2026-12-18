/// Native Windows GDI + GDI+ backend for crisp ClearType Segoe UI text,
/// anti-aliased rounded rects/circles/paths, bilinear ImageBlit, and PNG screenshots.
module gdi_backend;

version (Windows):

import core.sys.windows.windows;
import dew.backend.iface;
import dew.display_list;
import dew.screenshot : ScreenshotBackend;
import std.algorithm : max, min;
import std.math : floor, round;
import std.utf : toUTF16;

private enum int CLEARTYPE_QUALITY = 5;
private enum int FW_SEMIBOLD = 600;
private enum int HALFTONE = 4;

// GDI+ flat C API declarations (gdiplus.dll)
private alias GpStatus = int;
private alias GpGraphics = void;
private alias GpBrush = void;
private alias GpSolidFill = void;
private alias GpPen = void;
private alias GpPath = void;
private alias ARGB = uint;

private enum int UnitPixel = 2;
private enum int SmoothingModeAntiAlias = 4;
private enum int FillModeAlternate = 0;
private enum int LineCapRound = 2;
private enum int LineJoinRound = 2;

private struct GdiplusStartupInput {
    uint GdiplusVersion = 1;
    void* DebugEventCallback = null;
    BOOL SuppressBackgroundThread = FALSE;
    BOOL SuppressExternalCodecs = FALSE;
}

private extern (Windows) nothrow @nogc {
    GpStatus GdiplusStartup(size_t* token, const GdiplusStartupInput* input, void* output);
    void GdiplusShutdown(size_t token);

    GpStatus GdipCreateFromHDC(HDC hdc, GpGraphics** graphics);
    GpStatus GdipDeleteGraphics(GpGraphics* graphics);
    GpStatus GdipSetSmoothingMode(GpGraphics* graphics, int smoothingMode);
    GpStatus GdipSetClipRect(GpGraphics* graphics, float x, float y, float width, float height, int combineMode);
    GpStatus GdipResetClip(GpGraphics* graphics);

    GpStatus GdipCreateSolidFill(ARGB color, GpSolidFill** brush);
    GpStatus GdipDeleteBrush(GpBrush* brush);
    GpStatus GdipCreatePen1(ARGB color, float width, int unit, GpPen** pen);
    GpStatus GdipSetPenStartCap(GpPen* pen, int startCap);
    GpStatus GdipSetPenEndCap(GpPen* pen, int endCap);
    GpStatus GdipSetPenLineJoin(GpPen* pen, int lineJoin);
    GpStatus GdipDeletePen(GpPen* pen);

    GpStatus GdipFillRectangle(GpGraphics* graphics, GpBrush* brush, float x, float y, float width, float height);
    GpStatus GdipDrawRectangle(GpGraphics* graphics, GpPen* pen, float x, float y, float width, float height);
    GpStatus GdipFillEllipse(GpGraphics* graphics, GpBrush* brush, float x, float y, float width, float height);
    GpStatus GdipDrawEllipse(GpGraphics* graphics, GpPen* pen, float x, float y, float width, float height);
    GpStatus GdipDrawLine(GpGraphics* graphics, GpPen* pen, float x1, float y1, float x2, float y2);

    GpStatus GdipCreatePath(int brushMode, GpPath** path);
    GpStatus GdipDeletePath(GpPath* path);
    GpStatus GdipAddPathArc(GpPath* path, float x, float y, float width, float height, float startAngle, float sweepAngle);
    GpStatus GdipAddPathLine(GpPath* path, float x1, float y1, float x2, float y2);
    GpStatus GdipClosePathFigure(GpPath* path);
    GpStatus GdipStartPathFigure(GpPath* path);
    GpStatus GdipFillPath(GpGraphics* graphics, GpBrush* brush, GpPath* path);
    GpStatus GdipDrawPath(GpGraphics* graphics, GpPen* pen, GpPath* path);

    int SetStretchBltMode(HDC hdc, int mode);
    BOOL SetBrushOrgEx(HDC hdc, int x, int y, POINT* pt);
    HGDIOBJ GetStockObject(int i);
}

private ARGB toArgb(ColorRgba c) @safe @nogc pure nothrow {
    return (cast(uint) c.a << 24)
        | (cast(uint) c.r << 16)
        | (cast(uint) c.g << 8)
        | cast(uint) c.b;
}

private COLORREF toColorRef(ColorRgba c) @safe @nogc pure nothrow {
    return cast(COLORREF)((cast(uint) c.b << 16) | (cast(uint) c.g << 8) | cast(uint) c.r);
}

private struct FontEntry {
    int pxHeight;
    bool bold;
    HFONT hf;
}

private struct FontCache {
    FontEntry[32] entries;
    size_t count;

    HFONT get(float fontSize, bool bold) @trusted @nogc nothrow {
        int px = cast(int) round(fontSize);
        if (px < 9) px = 9;
        if (px > 72) px = 72;
        foreach (i; 0 .. count) {
            if (entries[i].pxHeight == px && entries[i].bold == bold) {
                return entries[i].hf;
            }
        }
        HFONT hf = CreateFontW(
            -px, 0, 0, 0,
            bold ? FW_SEMIBOLD : FW_NORMAL,
            FALSE, FALSE, FALSE,
            DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            CLEARTYPE_QUALITY,
            DEFAULT_PITCH | FF_DONTCARE,
            "Segoe UI"w.ptr
        );
        if (hf !is null && count < entries.length) {
            entries[count++] = FontEntry(px, bold, hf);
        }
        return hf;
    }

    void clear() @trusted @nogc nothrow {
        foreach (i; 0 .. count) {
            if (entries[i].hf !is null) DeleteObject(entries[i].hf);
            entries[i].hf = null;
        }
        count = 0;
    }
}

private HDC gMeasureDc = null;
private HBITMAP gMeasureDib = null;
private HGDIOBJ gMeasureOldBmp = null;
private FontCache gMeasureFonts;

/**
 * Exact Win32 Segoe UI ClearType text measurement hooked into `dew.layout.setTextMeasure`.
 */
float gdiMeasureText(const(char)[] text, float fontSize, bool bold) @trusted @nogc nothrow {
    if (text.length == 0) return 0f;
    try {
        if (gMeasureDc is null) {
            gMeasureDc = CreateCompatibleDC(null);
            if (gMeasureDc !is null && gMeasureDib is null) {
                BITMAPINFO bi;
                bi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
                bi.bmiHeader.biWidth = 1;
                bi.bmiHeader.biHeight = -1;
                bi.bmiHeader.biPlanes = 1;
                bi.bmiHeader.biBitCount = 32;
                bi.bmiHeader.biCompression = BI_RGB;
                void* p;
                gMeasureDib = CreateDIBSection(gMeasureDc, &bi, DIB_RGB_COLORS, &p, null, 0);
                if (gMeasureDib !is null)
                    gMeasureOldBmp = SelectObject(gMeasureDc, gMeasureDib);
            }
        }
        if (gMeasureDc is null) {
            return text.length * fontSize * (bold ? 0.60f : 0.54f);
        }
        HFONT hf = gMeasureFonts.get(fontSize, bold);
        HGDIOBJ oldFont = SelectObject(gMeasureDc, hf);
        scope (exit) SelectObject(gMeasureDc, oldFont);

        wchar[512] wbuf;
        size_t wlen = 0;
        // Fast UTF-8 -> UTF-16 conversion into stack buffer via MultiByteToWideChar
        int needed = MultiByteToWideChar(
            CP_UTF8, 0,
            text.ptr, cast(int) text.length,
            wbuf.ptr, cast(int) wbuf.length
        );
        if (needed <= 0) {
            return text.length * fontSize * (bold ? 0.60f : 0.54f);
        }
        wlen = cast(size_t) needed;
        SIZE sz;
        if (GetTextExtentExPointW(gMeasureDc, wbuf.ptr, cast(int) wlen, 0, null, null, &sz)) {
            return cast(float) sz.cx;
        }
    } catch (Throwable) {
    }
    return text.length * fontSize * (bold ? 0.60f : 0.54f);
}

final class GdiBackend : RenderBackend, ScreenshotBackend {
    private uint _width;
    private uint _height;
    private HDC _memDc;
    private HBITMAP _dib;
    private HGDIOBJ _oldBmp;
    private ubyte* _bits;
    private size_t _gpToken;
    private bool _gpStarted;
    private FontCache _fonts;
    private ubyte[] _imgScratch;

    private struct ClipRect {
        float x, y, w, h;
    }
    private ClipRect[32] _clipStack;
    private size_t _clipDepth;

    private struct PathPt {
        float x, y;
        bool move;
    }
    private PathPt[256] _pathPts;
    private size_t _pathLen;

    this(uint w = 1160, uint h = 760) @trusted {
        GdiplusStartupInput input;
        if (GdiplusStartup(&_gpToken, &input, null) == 0) {
            _gpStarted = true;
        }
        _memDc = CreateCompatibleDC(null);
        resize(w, h);
    }

    ~this() @trusted {
        shutdown();
    }

    @property HDC memDc() @safe @nogc nothrow { return _memDc; }
    @property uint width() const @safe @nogc nothrow { return _width; }
    @property uint height() const @safe @nogc nothrow { return _height; }

    override void resize(uint w, uint h) @trusted {
        if (w == 0) w = 1;
        if (h == 0) h = 1;
        if (_dib !is null && w == _width && h == _height) return;

        releaseSurface();

        _width = w;
        _height = h;
        if (_memDc is null) {
            _memDc = CreateCompatibleDC(null);
        }

        BITMAPINFO bmi;
        bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
        bmi.bmiHeader.biWidth = cast(LONG) w;
        bmi.bmiHeader.biHeight = -cast(LONG) h; // top-down BGRA
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;

        void* rawBits = null;
        _dib = CreateDIBSection(_memDc, &bmi, DIB_RGB_COLORS, &rawBits, null, 0);
        if (_dib !is null && rawBits !is null) {
            _bits = cast(ubyte*) rawBits;
            _oldBmp = SelectObject(_memDc, _dib);
        } else {
            _bits = null;
        }
    }

    private void releaseSurface() @trusted nothrow {
        if (_memDc !is null && _oldBmp !is null) {
            SelectObject(_memDc, _oldBmp);
            _oldBmp = null;
        }
        if (_dib !is null) {
            DeleteObject(_dib);
            _dib = null;
        }
        _bits = null;
    }

    override void shutdown() @trusted {
        releaseSurface();
        _fonts.clear();
        if (_memDc !is null) {
            DeleteDC(_memDc);
            _memDc = null;
        }
        if (_gpStarted) {
            GdiplusShutdown(_gpToken);
            _gpStarted = false;
        }
    }

    override void present(ref DisplayList list, uint w, uint h) @trusted {
        if (w != _width || h != _height) {
            resize(w, h);
        }
        if (_memDc is null || _bits is null) return;

        _clipDepth = 0;
        _pathLen = 0;

        GpGraphics* gp = null;
        if (_gpStarted) {
            GdipCreateFromHDC(_memDc, &gp);
            if (gp !is null) {
                GdipSetSmoothingMode(gp, SmoothingModeAntiAlias);
            }
        }
        scope (exit) {
            if (gp !is null) GdipDeleteGraphics(gp);
        }

        // Clear to dark neutral base before replay
        fillSolidRect(gp, 0, 0, cast(float) _width, cast(float) _height, ColorRgba.rgb(24, 24, 27));

        foreach (ref cmd; list.cmds) {
            final switch (cmd.op) {
                case DrawOp.FillRect:
                    fillSolidRect(gp, cmd.x, cmd.y, cmd.w, cmd.h, cmd.color);
                    break;
                case DrawOp.StrokeRect:
                    strokeSolidRect(gp, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param > 0 ? cmd.param : 1.0f, cmd.color);
                    break;
                case DrawOp.FillRoundedRect:
                    fillRoundedRect(gp, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param, cmd.color);
                    break;
                case DrawOp.FillCircle:
                    fillCircle(gp, cmd.x, cmd.y, cmd.param, cmd.color);
                    break;
                case DrawOp.StrokeCircle:
                    strokeCircle(gp, cmd.x, cmd.y, cmd.w, cmd.param > 0 ? cmd.param : 1.0f, cmd.color);
                    break;
                case DrawOp.Line:
                    drawLine(gp, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param > 0 ? cmd.param : 1.0f, cmd.color);
                    break;
                case DrawOp.TextRun:
                    // Gdip graphics uses GDI DC; draw text via ClearType GDI directly
                    drawTextRun(cmd.x, cmd.y, cmd.fontSize, cmd.bold, cmd.text, cmd.color);
                    break;
                case DrawOp.ClipPush:
                    pushClip(gp, cmd.x, cmd.y, cmd.w, cmd.h);
                    break;
                case DrawOp.ClipPop:
                    popClip(gp);
                    break;
                case DrawOp.PathBegin:
                    _pathLen = 0;
                    break;
                case DrawOp.PathMoveTo:
                    if (_pathLen < _pathPts.length) {
                        _pathPts[_pathLen++] = PathPt(cmd.x, cmd.y, true);
                    }
                    break;
                case DrawOp.PathLineTo:
                case DrawOp.PathQuadTo:
                case DrawOp.PathCubicTo:
                    if (_pathLen < _pathPts.length) {
                        _pathPts[_pathLen++] = PathPt(cmd.x, cmd.y, false);
                    }
                    break;
                case DrawOp.PathClose:
                    flushPolygon(gp, true, false, 1.0f, ColorRgba.init);
                    break;
                case DrawOp.PathFill:
                    flushPolygon(gp, true, true, 1.0f, cmd.color);
                    break;
                case DrawOp.PathStroke:
                    flushPolygon(gp, false, false, cmd.param > 0 ? cmd.param : 1.0f, cmd.color);
                    break;
                case DrawOp.ImageBlit:
                    blitRgbaImage(cmd.x, cmd.y, cmd.w, cmd.h, cmd.srcW, cmd.srcH, cmd.pixels);
                    break;
            }
        }
    }

    void blitToWindow(HDC dstDc, int dstW, int dstH) @trusted nothrow {
        if (_memDc is null || dstDc is null || dstW <= 0 || dstH <= 0) return;
        BitBlt(dstDc, 0, 0, dstW, dstH, _memDc, 0, 0, SRCCOPY);
    }

    override bool captureRgba(out ubyte[] rgba, out uint width, out uint height) @trusted {
        if (_bits is null || _width == 0 || _height == 0) return false;
        width = _width;
        height = _height;
        size_t pxCount = cast(size_t) _width * _height;
        rgba.length = pxCount * 4;
        foreach (i; 0 .. pxCount) {
            size_t o = i * 4;
            // DIB is BGRA, and GDI ClearType text zeroes alpha -> force 255 for opaque window framebuffer
            rgba[o + 0] = _bits[o + 2];
            rgba[o + 1] = _bits[o + 1];
            rgba[o + 2] = _bits[o + 0];
            rgba[o + 3] = 255;
        }
        return true;
    }

    private void applyClip(GpGraphics* gp) @trusted nothrow {
        if (gp !is null) {
            GdipResetClip(gp);
            foreach (i; 0 .. _clipDepth) {
                const r = _clipStack[i];
                GdipSetClipRect(gp, r.x, r.y, max(0.0f, r.w), max(0.0f, r.h), i == 0 ? 0 : 1);
            }
        }
        SelectClipRgn(_memDc, null);
        if (_clipDepth > 0) {
            float x0 = 0, y0 = 0, x1 = cast(float) _width, y1 = cast(float) _height;
            foreach (i; 0 .. _clipDepth) {
                const r = _clipStack[i];
                x0 = max(x0, r.x);
                y0 = max(y0, r.y);
                x1 = min(x1, r.x + r.w);
                y1 = min(y1, r.y + r.h);
            }
            HRGN rgn = CreateRectRgn(cast(int) x0, cast(int) y0, cast(int) max(x0, x1), cast(int) max(y0, y1));
            if (rgn !is null) {
                SelectClipRgn(_memDc, rgn);
                DeleteObject(rgn);
            }
        }
    }

    private void pushClip(GpGraphics* gp, float x, float y, float w, float h) @trusted nothrow {
        if (_clipDepth < _clipStack.length) {
            _clipStack[_clipDepth++] = ClipRect(x, y, w, h);
        }
        applyClip(gp);
    }

    private void popClip(GpGraphics* gp) @trusted nothrow {
        if (_clipDepth > 0) _clipDepth--;
        applyClip(gp);
    }

    private void fillSolidRect(GpGraphics* gp, float x, float y, float w, float h, ColorRgba c) @trusted nothrow {
        if (w <= 0 || h <= 0 || c.a == 0) return;
        if (gp !is null) {
            GpSolidFill* br = null;
            if (GdipCreateSolidFill(toArgb(c), &br) == 0 && br !is null) {
                GdipFillRectangle(gp, br, x, y, w, h);
                GdipDeleteBrush(br);
                return;
            }
        }
        RECT rc = RECT(cast(LONG) x, cast(LONG) y, cast(LONG)(x + w), cast(LONG)(y + h));
        HBRUSH hbr = CreateSolidBrush(toColorRef(c));
        FillRect(_memDc, &rc, hbr);
        DeleteObject(hbr);
    }

    private void strokeSolidRect(GpGraphics* gp, float x, float y, float w, float h, float sw, ColorRgba c) @trusted nothrow {
        if (w <= 0 || h <= 0 || c.a == 0) return;
        if (gp !is null) {
            GpPen* pen = null;
            if (GdipCreatePen1(toArgb(c), sw, UnitPixel, &pen) == 0 && pen !is null) {
                GdipDrawRectangle(gp, pen, x + 0.5f, y + 0.5f, max(0.0f, w - 1.0f), max(0.0f, h - 1.0f));
                GdipDeletePen(pen);
            }
        }
    }

    private GpPath* makeRoundedPath(float x, float y, float w, float h, float radius) @trusted nothrow {
        GpPath* path = null;
        if (GdipCreatePath(FillModeAlternate, &path) != 0 || path is null) return null;
        float r = min(radius, min(w * 0.5f, h * 0.5f));
        if (r <= 0.5f) {
            GdipAddPathLine(path, x, y, x + w, y);
            GdipAddPathLine(path, x + w, y, x + w, y + h);
            GdipAddPathLine(path, x + w, y + h, x, y + h);
            GdipClosePathFigure(path);
            return path;
        }
        float d = r * 2.0f;
        GdipAddPathArc(path, x, y, d, d, 180.0f, 90.0f);
        GdipAddPathArc(path, x + w - d, y, d, d, 270.0f, 90.0f);
        GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0.0f, 90.0f);
        GdipAddPathArc(path, x, y + h - d, d, d, 90.0f, 90.0f);
        GdipClosePathFigure(path);
        return path;
    }

    private void fillRoundedRect(GpGraphics* gp, float x, float y, float w, float h, float r, ColorRgba c) @trusted nothrow {
        if (w <= 0 || h <= 0 || c.a == 0) return;
        if (r <= 0.5f) {
            fillSolidRect(gp, x, y, w, h, c);
            return;
        }
        if (gp !is null) {
            GpPath* path = makeRoundedPath(x, y, w, h, r);
            if (path !is null) {
                GpSolidFill* br = null;
                if (GdipCreateSolidFill(toArgb(c), &br) == 0 && br !is null) {
                    GdipFillPath(gp, br, path);
                    GdipDeleteBrush(br);
                }
                GdipDeletePath(path);
                return;
            }
        }
        fillSolidRect(gp, x, y, w, h, c);
    }

    private void fillCircle(GpGraphics* gp, float cx, float cy, float r, ColorRgba c) @trusted nothrow {
        if (r <= 0 || c.a == 0 || gp is null) return;
        GpSolidFill* br = null;
        if (GdipCreateSolidFill(toArgb(c), &br) == 0 && br !is null) {
            GdipFillEllipse(gp, br, cx - r, cy - r, r * 2.0f, r * 2.0f);
            GdipDeleteBrush(br);
        }
    }

    private void strokeCircle(GpGraphics* gp, float cx, float cy, float r, float sw, ColorRgba c) @trusted nothrow {
        if (r <= 0 || c.a == 0 || gp is null) return;
        GpPen* pen = null;
        if (GdipCreatePen1(toArgb(c), sw, UnitPixel, &pen) == 0 && pen !is null) {
            GdipDrawEllipse(gp, pen, cx - r, cy - r, r * 2.0f, r * 2.0f);
            GdipDeletePen(pen);
        }
    }

    private void drawLine(GpGraphics* gp, float x1, float y1, float x2, float y2, float sw, ColorRgba c) @trusted nothrow {
        if (c.a == 0 || gp is null) return;
        GpPen* pen = null;
        if (GdipCreatePen1(toArgb(c), sw, UnitPixel, &pen) == 0 && pen !is null) {
            GdipSetPenStartCap(pen, LineCapRound);
            GdipSetPenEndCap(pen, LineCapRound);
            GdipDrawLine(gp, pen, x1, y1, x2, y2);
            GdipDeletePen(pen);
        }
    }

    private bool _pathClosed = false;

    private void flushPolygon(GpGraphics* gp, bool isCloseOnly, bool fill, float sw, ColorRgba c) @trusted nothrow {
        if (isCloseOnly && !fill) {
            _pathClosed = true;
            return;
        }
        if (gp is null || _pathLen < 2 || c.a == 0) {
            _pathLen = 0;
            _pathClosed = false;
            return;
        }
        GpPath* path = null;
        if (GdipCreatePath(FillModeAlternate, &path) != 0 || path is null) {
            _pathLen = 0;
            _pathClosed = false;
            return;
        }
        scope (exit) {
            GdipDeletePath(path);
            _pathLen = 0;
            _pathClosed = false;
        }

        for (size_t i = 1; i < _pathLen; i++) {
            if (_pathPts[i].move) {
                GdipStartPathFigure(path);
            } else {
                GdipAddPathLine(path, _pathPts[i - 1].x, _pathPts[i - 1].y, _pathPts[i].x, _pathPts[i].y);
            }
        }
        if (_pathClosed || fill) {
            GdipClosePathFigure(path);
        }

        if (fill) {
            GpSolidFill* br = null;
            if (GdipCreateSolidFill(toArgb(c), &br) == 0 && br !is null) {
                GdipFillPath(gp, br, path);
                GdipDeleteBrush(br);
            }
        } else {
            GpPen* pen = null;
            if (GdipCreatePen1(toArgb(c), sw, UnitPixel, &pen) == 0 && pen !is null) {
                GdipSetPenStartCap(pen, LineCapRound);
                GdipSetPenEndCap(pen, LineCapRound);
                GdipSetPenLineJoin(pen, LineJoinRound);
                GdipDrawPath(gp, pen, path);
                GdipDeletePen(pen);
            }
        }
    }

    private void drawTextRun(float x, float baselineY, float fontSize, bool bold, const(char)[] text, ColorRgba c) @trusted nothrow {
        if (text.length == 0 || c.a == 0) return;
        HFONT hf = _fonts.get(fontSize, bold);
        if (hf is null) return;

        HGDIOBJ oldFont = SelectObject(_memDc, hf);
        scope (exit) SelectObject(_memDc, oldFont);

        SetBkMode(_memDc, TRANSPARENT);
        SetTextColor(_memDc, toColorRef(c));

        // Convert Dew baseline coordinate to Win32 top-left coordinate using font ascent
        TEXTMETRICW tm;
        int topY = cast(int) round(baselineY - fontSize);
        if (GetTextMetricsW(_memDc, &tm)) {
            topY = cast(int) round(baselineY - cast(float) tm.tmAscent * 0.88f);
        }

        wchar[512] wbuf;
        int wlen = MultiByteToWideChar(
            CP_UTF8, 0,
            text.ptr, cast(int) text.length,
            wbuf.ptr, cast(int) wbuf.length
        );
        if (wlen > 0) {
            TextOutW(_memDc, cast(int) floor(x + 0.5f), topY, wbuf.ptr, wlen);
        }
    }

    private void blitRgbaImage(float dx, float dy, float dw, float dh, uint srcW, uint srcH, const(ubyte)[] rgba) @trusted nothrow {
        if (dw <= 0 || dh <= 0 || srcW == 0 || srcH == 0) return;
        size_t need = cast(size_t) srcW * srcH * 4;
        if (rgba.length < need) return;

        if (_imgScratch.length < need) {
            _imgScratch.length = need;
        }
        size_t pxCount = cast(size_t) srcW * srcH;
        for (size_t i = 0; i < pxCount; i++) {
            size_t o = i * 4;
            _imgScratch[o + 0] = rgba[o + 2]; // B
            _imgScratch[o + 1] = rgba[o + 1]; // G
            _imgScratch[o + 2] = rgba[o + 0]; // R
            _imgScratch[o + 3] = 255;
        }

        BITMAPINFO bmi;
        bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
        bmi.bmiHeader.biWidth = cast(LONG) srcW;
        bmi.bmiHeader.biHeight = -cast(LONG) srcH;
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;

        SetStretchBltMode(_memDc, HALFTONE);
        SetBrushOrgEx(_memDc, 0, 0, null);
        StretchDIBits(
            _memDc,
            cast(int) round(dx), cast(int) round(dy),
            cast(int) round(dw), cast(int) round(dh),
            0, 0, cast(int) srcW, cast(int) srcH,
            _imgScratch.ptr,
            &bmi,
            DIB_RGB_COLORS,
            SRCCOPY
        );
    }
}
