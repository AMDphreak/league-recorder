module platform_host;

import dew;
import dew.layout : setTextMeasure;
import dui;
import theme_engine : detectSystemThemeMode;

struct DesktopHostCallbacks {
    void delegate(float dtMs) @safe onTick;
    void delegate(float deltaY) @safe onWheel;
    void delegate(ThemeMode mode) @safe onSystemThemeChanged;
    void delegate() @safe onShutdown;
}

void installNativeTextMeasure() @trusted {
    version (Windows) {
        import gdi_backend : gdiMeasureText;
        setTextMeasure(&gdiMeasureText);
    } else version (OSX) {
        setTextMeasure(&osxMeasureText);
    }
}

version (Windows) {
    import core.sys.windows.windows;
    import gdi_backend;
    import std.utf : toUTF16z;

    private enum DWORD DWMWA_USE_IMMERSIVE_DARK_MODE_ATTR = 20;
    private extern (Windows) HRESULT DwmSetWindowAttribute(HWND hwnd, DWORD dwAttribute, const(void)* pvAttribute, DWORD cbAttribute);

    private struct Win32HostCtx {
        DuiApp* app;
        GdiBackend backend;
        HWND hwnd;
        DesktopHostCallbacks hooks;
        bool lastDarkTitlebar;
        bool needsInitialSync;
    }

    private __gshared Win32HostCtx* gCtx = null;

    private void syncTitlebarTheme(Win32HostCtx* ctx) @trusted {
        if (ctx is null || ctx.hwnd is null || ctx.app is null) return;
        bool isDark = (ctx.app.theme.mode == ThemeMode.dark);
        if (isDark == ctx.lastDarkTitlebar && !ctx.needsInitialSync) return;
        ctx.lastDarkTitlebar = isDark;
        ctx.needsInitialSync = false;
        BOOL val = isDark ? TRUE : FALSE;
        DwmSetWindowAttribute(ctx.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE_ATTR, &val, val.sizeof);
    }

    private void syncClientSize(Win32HostCtx* ctx) @trusted {
        if (ctx is null || ctx.hwnd is null || ctx.app is null) return;
        RECT rc;
        if (!GetClientRect(ctx.hwnd, &rc)) return;
        int w = rc.right - rc.left;
        int h = rc.bottom - rc.top;
        if (w <= 0 || h <= 0) return;
        ctx.app.dew.syncFromFramebuffer(w, h, ScaleFactor(1.0f, 1.0f));
        ctx.app.resize(cast(float) w, cast(float) h);
    }

    private void renderAndPresent(Win32HostCtx* ctx, float dtMs = 16.0f) @trusted {
        if (ctx is null || ctx.app is null || ctx.hwnd is null) return;
        syncTitlebarTheme(ctx);
        ctx.app.frame(dtMs);
        HDC hdc = GetDC(ctx.hwnd);
        if (hdc !is null) {
            scope (exit) ReleaseDC(ctx.hwnd, hdc);
            RECT rc;
            if (GetClientRect(ctx.hwnd, &rc)) {
                ctx.backend.blitToWindow(hdc, rc.right - rc.left, rc.bottom - rc.top);
            }
        }
    }

    private const(char)[] mapVirtualKey(WPARAM vk) pure @nogc nothrow {
        switch (vk) {
            case VK_BACK:   return "Backspace";
            case VK_TAB:    return "Tab";
            case VK_RETURN: return "Enter";
            case VK_ESCAPE: return "Escape";
            case VK_DELETE: return "Delete";
            case VK_LEFT:   return "ArrowLeft";
            case VK_RIGHT:  return "ArrowRight";
            case VK_UP:     return "ArrowUp";
            case VK_DOWN:   return "ArrowDown";
            case VK_HOME:   return "Home";
            case VK_END:    return "End";
            default:        return null;
        }
    }

    private PointerEvent makePointerEvent(LPARAM lp, PointerPhase phase, bool pressed) pure @nogc nothrow {
        int x = cast(short)(lp & 0xFFFF);
        int y = cast(short)((lp >> 16) & 0xFFFF);
        PointerEvent ev;
        ev.x = cast(float) x;
        ev.y = cast(float) y;
        ev.kind = PointerKind.Mouse;
        ev.phase = phase;
        ev.button = PointerButton.Left;
        ev.pressed = pressed;
        ev.primary = true;
        return ev;
    }

    private extern (Windows) LRESULT wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) nothrow {
        auto ctx = gCtx;
        try {
            switch (msg) {
                case WM_GETMINMAXINFO: {
                    auto mmi = cast(MINMAXINFO*) lp;
                    if (mmi !is null) {
                        mmi.ptMinTrackSize.x = 860;
                        mmi.ptMinTrackSize.y = 580;
                    }
                    return 0;
                }

                case WM_SIZE:
                    if (ctx !is null) {
                        syncClientSize(ctx);
                        renderAndPresent(ctx, 0);
                    }
                    return 0;

                case WM_ERASEBKGND:
                    return 1;

                case WM_PAINT: {
                    PAINTSTRUCT ps;
                    HDC hdc = BeginPaint(hwnd, &ps);
                    if (ctx !is null) {
                        syncTitlebarTheme(ctx);
                        ctx.app.frame(0);
                        RECT rc;
                        if (GetClientRect(hwnd, &rc)) {
                            ctx.backend.blitToWindow(hdc, rc.right - rc.left, rc.bottom - rc.top);
                        }
                    }
                    EndPaint(hwnd, &ps);
                    return 0;
                }

                case WM_MOUSEMOVE:
                    if (ctx !is null) {
                        bool down = (wp & MK_LBUTTON) != 0;
                        ctx.app.pointer(makePointerEvent(lp, PointerPhase.Move, down));
                        renderAndPresent(ctx, 0);
                    }
                    return 0;

                case WM_LBUTTONDOWN:
                    SetCapture(hwnd);
                    if (ctx !is null) {
                        ctx.app.pointer(makePointerEvent(lp, PointerPhase.Down, true));
                        renderAndPresent(ctx, 0);
                    }
                    return 0;

                case WM_LBUTTONUP:
                    ReleaseCapture();
                    if (ctx !is null) {
                        ctx.app.pointer(makePointerEvent(lp, PointerPhase.Up, false));
                        renderAndPresent(ctx, 0);
                    }
                    return 0;

                case WM_MOUSEWHEEL:
                    if (ctx !is null && ctx.hooks.onWheel !is null) {
                        short delta = cast(short)((wp >> 16) & 0xFFFF);
                        ctx.hooks.onWheel(cast(float)(-delta) * 0.45f);
                        renderAndPresent(ctx, 0);
                    }
                    return 0;

                case WM_KEYDOWN:
                    if (ctx !is null) {
                        auto name = mapVirtualKey(wp);
                        if (name.length > 0) {
                            KeyEvent ev;
                            ev.phase = KeyPhase.Down;
                            ev.key = name.idup;
                            ev.shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                            ev.ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                            ev.alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                            if (ctx.app.key(ev)) {
                                renderAndPresent(ctx, 0);
                            }
                        }
                    }
                    return 0;

                case WM_CHAR:
                    if (ctx !is null && wp >= 32 && wp != 127) {
                        KeyEvent ev;
                        ev.phase = KeyPhase.Down;
                        char[4] utf8Buf;
                        import std.utf : encode;
                        size_t n = encode(utf8Buf, cast(dchar) wp);
                        ev.key = utf8Buf[0 .. n].idup;
                        if (ctx.app.key(ev)) {
                            renderAndPresent(ctx, 0);
                        }
                    }
                    return 0;

                case WM_SETTINGCHANGE:
                    if (ctx !is null && ctx.hooks.onSystemThemeChanged !is null) {
                        import core.stdc.wchar_ : wcscmp;
                        if (lp != 0 && wcscmp(cast(const(wchar)*) lp, "ImmersiveColorSet"w.ptr) == 0) {
                            ctx.hooks.onSystemThemeChanged(detectSystemThemeMode());
                            renderAndPresent(ctx, 16.0f);
                        }
                    }
                    return 0;

                case WM_TIMER:
                    if (ctx !is null) {
                        if (wp == 1) {
                            if (ctx.hooks.onTick !is null) {
                                ctx.hooks.onTick(16.0f);
                            }
                            if (ctx.app.needsRebuild || ctx.app.theme.animating) {
                                renderAndPresent(ctx, 16.0f);
                            }
                        } else if (wp == 2) {
                            if (ctx.hooks.onTick !is null) {
                                ctx.hooks.onTick(250.0f);
                            }
                            if (ctx.app.needsRebuild || ctx.app.theme.animating) {
                                renderAndPresent(ctx, 16.0f);
                            }
                        }
                    }
                    return 0;

                case WM_CLOSE:
                    if (ctx !is null && ctx.hooks.onShutdown !is null) {
                        ctx.hooks.onShutdown();
                    }
                    DestroyWindow(hwnd);
                    return 0;

                case WM_DESTROY:
                    PostQuitMessage(0);
                    return 0;

                default:
                    return DefWindowProcW(hwnd, msg, wp, lp);
            }
        } catch (Throwable) {
            return 0;
        }
    }

    int runDesktopWindow(
        ref DuiApp app,
        string title,
        DesktopHostCallbacks hooks,
        uint winW = 1160,
        uint winH = 760
    ) @trusted {
        installNativeTextMeasure();

        HINSTANCE hInst = GetModuleHandleW(null);
        auto className = toUTF16z("LeagueRecorderDuiWindowClass");

        WNDCLASSEXW wc;
        wc.cbSize = WNDCLASSEXW.sizeof;
        wc.style = CS_HREDRAW | CS_VREDRAW;
        wc.lpfnWndProc = &wndProc;
        wc.hInstance = hInst;
        wc.hCursor = LoadCursorW(null, cast(LPCWSTR) IDC_ARROW);
        wc.hIcon = LoadIconW(null, cast(LPCWSTR) IDI_APPLICATION);
        wc.lpszClassName = className;

        if (!RegisterClassExW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
            return 1;
        }

        auto backend = new GdiBackend(winW, winH);
        app.dew.backend = backend;

        Win32HostCtx ctx;
        ctx.app = &app;
        ctx.backend = backend;
        ctx.hooks = hooks;
        ctx.needsInitialSync = true;
        gCtx = &ctx;
        scope (exit) {
            gCtx = null;
            backend.shutdown();
        }

        RECT adj = RECT(0, 0, cast(LONG) winW, cast(LONG) winH);
        AdjustWindowRect(&adj, WS_OVERLAPPEDWINDOW, FALSE);

        HWND hwnd = CreateWindowExW(
            0,
            className,
            toUTF16z(title),
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            CW_USEDEFAULT, CW_USEDEFAULT,
            adj.right - adj.left,
            adj.bottom - adj.top,
            null,
            null,
            hInst,
            null
        );
        if (hwnd is null) {
            return 1;
        }
        ctx.hwnd = hwnd;

        SetTimer(hwnd, 1, 16, null);
        SetTimer(hwnd, 2, 250, null);
        scope (exit) {
            KillTimer(hwnd, 1);
            KillTimer(hwnd, 2);
        }

        syncClientSize(&ctx);
        syncTitlebarTheme(&ctx);
        renderAndPresent(&ctx, 0);
        ShowWindow(hwnd, SW_SHOW);
        UpdateWindow(hwnd);

        MSG msg;
        while (GetMessageW(&msg, null, 0, 0) > 0) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        return cast(int) msg.wParam;
    }
} else version (OSX) {
    import std.string : toStringz;

    private extern (C) {
        struct LRDrawCmd {
            ubyte op;
            float x, y, w, h, param;
            ubyte r, g, b, a;
            const(char)* text;
            size_t textLen;
            float fontSize;
            bool bold;
            uint srcW, srcH;
            const(ubyte)* pixels;
        }

        struct LRHostCallbacks {
            void function(void* ctx, float w, float h) nothrow onResize;
            void function(void* ctx, ubyte phase, float x, float y, bool pressed) nothrow onPointer;
            void function(void* ctx, float deltaY) nothrow onWheel;
            void function(void* ctx, const(char)* key, size_t len, bool shift, bool ctrl, bool alt) nothrow onKey;
            void function(void* ctx, float dtMs) nothrow onTick;
            void function(void* ctx, bool isDark) nothrow onThemeChanged;
            void function(void* ctx) nothrow onShutdown;
            const(LRDrawCmd)* function(void* ctx, size_t* outCount) nothrow getCmds;
        }

        float lr_macos_measure_text(const(char)* text, size_t len, float fontSize, bool bold) @nogc nothrow;
        int lr_macos_run(const(char)* title, uint width, uint height, void* ctx, LRHostCallbacks callbacks);
    }

    float osxMeasureText(const(char)[] text, float fontSize, bool bold) @trusted @nogc nothrow {
        if (text.length == 0) return 0.0f;
        return lr_macos_measure_text(text.ptr, text.length, fontSize, bold);
    }

    private struct MacHostCtx {
        DuiApp* app;
        DesktopHostCallbacks hooks;
        LRDrawCmd[] cmdsBuf;
    }

    private extern (C) {
        void macOnResize(void* raw, float w, float h) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null || ctx.app is null) return;
            try {
                ctx.app.resize(w, h);
                ctx.app.frame(0);
            } catch (Throwable) {
            }
        }

        void macOnPointer(void* raw, ubyte phase, float x, float y, bool pressed) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null || ctx.app is null) return;
            try {
                PointerEvent ev;
                ev.x = x;
                ev.y = y;
                ev.kind = PointerKind.Mouse;
                ev.button = PointerButton.Left;
                ev.pressed = pressed;
                ev.primary = true;
                ev.phase = phase == 0 ? PointerPhase.Down : (phase == 2 ? PointerPhase.Up : PointerPhase.Move);
                ctx.app.pointer(ev);
                ctx.app.frame(0);
            } catch (Throwable) {
            }
        }

        void macOnWheel(void* raw, float deltaY) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null) return;
            try {
                if (ctx.hooks.onWheel !is null) ctx.hooks.onWheel(deltaY);
                if (ctx.app !is null) ctx.app.frame(0);
            } catch (Throwable) {
            }
        }

        void macOnKey(void* raw, const(char)* key, size_t len, bool shift, bool ctrl, bool alt) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null || ctx.app is null || key is null || len == 0) return;
            try {
                KeyEvent ev;
                ev.phase = KeyPhase.Down;
                ev.key = key[0 .. len].idup;
                ev.shift = shift;
                ev.ctrl = ctrl;
                ev.alt = alt;
                if (ctx.app.key(ev)) ctx.app.frame(0);
            } catch (Throwable) {
            }
        }

        void macOnTick(void* raw, float dtMs) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null || ctx.app is null) return;
            try {
                if (ctx.hooks.onTick !is null) ctx.hooks.onTick(dtMs);
                if (ctx.app.needsRebuild || ctx.app.theme.animating) {
                    ctx.app.frame(dtMs);
                }
            } catch (Throwable) {
            }
        }

        void macOnThemeChanged(void* raw, bool isDark) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null) return;
            try {
                if (ctx.hooks.onSystemThemeChanged !is null) {
                    ctx.hooks.onSystemThemeChanged(isDark ? ThemeMode.dark : ThemeMode.light);
                }
                if (ctx.app !is null) ctx.app.frame(16.0f);
            } catch (Throwable) {
            }
        }

        void macOnShutdown(void* raw) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null) return;
            try {
                if (ctx.hooks.onShutdown !is null) ctx.hooks.onShutdown();
            } catch (Throwable) {
            }
        }

        const(LRDrawCmd)* macGetCmds(void* raw, size_t* outCount) nothrow {
            auto ctx = cast(MacHostCtx*) raw;
            if (ctx is null || ctx.app is null) {
                *outCount = 0;
                return null;
            }
            try {
                if (ctx.app.needsRebuild) ctx.app.frame(0);
                auto src = ctx.app.dew.list.cmds;
                ctx.cmdsBuf.length = src.length;
                foreach (i, ref c; src) {
                    LRDrawCmd d;
                    d.op = cast(ubyte) c.op;
                    d.x = c.x;
                    d.y = c.y;
                    d.w = c.w;
                    d.h = c.h;
                    d.param = c.param;
                    d.r = c.color.r;
                    d.g = c.color.g;
                    d.b = c.color.b;
                    d.a = c.color.a;
                    d.text = c.text.length ? c.text.ptr : null;
                    d.textLen = c.text.length;
                    d.fontSize = c.fontSize;
                    d.bold = c.bold;
                    d.srcW = c.srcW;
                    d.srcH = c.srcH;
                    d.pixels = c.pixels.length ? c.pixels.ptr : null;
                    ctx.cmdsBuf[i] = d;
                }
                *outCount = ctx.cmdsBuf.length;
                return ctx.cmdsBuf.length ? ctx.cmdsBuf.ptr : null;
            } catch (Throwable) {
                *outCount = 0;
                return null;
            }
        }
    }

    int runDesktopWindow(
        ref DuiApp app,
        string title,
        DesktopHostCallbacks hooks,
        uint winW = 1160,
        uint winH = 760
    ) @trusted {
        installNativeTextMeasure();

        MacHostCtx ctx;
        ctx.app = &app;
        ctx.hooks = hooks;

        LRHostCallbacks cbs;
        cbs.onResize = &macOnResize;
        cbs.onPointer = &macOnPointer;
        cbs.onWheel = &macOnWheel;
        cbs.onKey = &macOnKey;
        cbs.onTick = &macOnTick;
        cbs.onThemeChanged = &macOnThemeChanged;
        cbs.onShutdown = &macOnShutdown;
        cbs.getCmds = &macGetCmds;

        return lr_macos_run(toStringz(title), winW, winH, &ctx, cbs);
    }
} else {
    int runDesktopWindow(
        ref DuiApp app,
        string title,
        DesktopHostCallbacks hooks,
        uint winW = 1160,
        uint winH = 760
    ) @trusted {
        return 1;
    }
}
