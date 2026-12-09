module app;

import app_ui;
import dew;
import dew.inspect : auditLayout;
import dew.screenshot : ScreenshotBackend, encodeRgbaToPng;
import dui;
import platform_host;
import std.algorithm : canFind;
import std.file : exists, mkdirRecurse, write;
import std.format : format;
import std.path : buildPath;
import std.stdio : stderr, writeln;
import tgc.gcobj;

version (Windows) {
    private bool hasValidStdHandle(uint stdId) @trusted nothrow @nogc {
        import core.sys.windows.windows : GetStdHandle, GetFileType,
            INVALID_HANDLE_VALUE, FILE_TYPE_UNKNOWN;
        auto h = GetStdHandle(stdId);
        return h !is null && h != INVALID_HANDLE_VALUE && GetFileType(h) != FILE_TYPE_UNKNOWN;
    }
}

private void safePrint(T...)(T args) @trusted nothrow {
    version (Windows) {
        import core.sys.windows.windows : STD_OUTPUT_HANDLE;
        if (!hasValidStdHandle(STD_OUTPUT_HANDLE)) return;
    }
    try {
        writeln(args);
    } catch (Throwable) {
    }
}

private void safeErr(T...)(T args) @trusted nothrow {
    version (Windows) {
        import core.sys.windows.windows : STD_ERROR_HANDLE;
        if (!hasValidStdHandle(STD_ERROR_HANDLE)) return;
    }
    try {
        stderr.writeln(args);
    } catch (Throwable) {
    }
}

private int renderScreenshots(ref LeagueRecorderModel model, ref DuiApp app, string outDir) @trusted {
    if (!exists(outDir)) mkdirRecurse(outDir);

    RenderBackend backend;
    ScreenshotBackend shot;
    version (Windows) {
        import gdi_backend : GdiBackend;
        auto gdi = new GdiBackend(1160, 760);
        backend = gdi;
        shot = gdi;
    } else {
        auto sw = new SoftwareBackend(1160, 760);
        backend = sw;
        shot = sw;
    }
    scope (exit) backend.shutdown();

    app.dew.backend = backend;
    app.resize(1160, 760);

    struct ShotSpec {
        string filename;
        size_t page;
        size_t viewMode;
        ThemeMode theme;
    }

    ShotSpec[] specs = [
        ShotSpec("light-grid.png", 0, 0, ThemeMode.light),
        ShotSpec("dark-grid.png", 0, 0, ThemeMode.dark),
        ShotSpec("dark-list.png", 0, 1, ThemeMode.dark),
        ShotSpec("dark-settings.png", 1, 0, ThemeMode.dark),
    ];

    foreach (spec; specs) {
        model.activePage = spec.page;
        model.viewModeIdx = spec.viewMode;
        model.themeCtrl.setMode(spec.theme, 1f);
        model.themeCtrl.tick(10f);
        model.themeCtrl.applyTo(app);
        app.requestRebuild();
        app.frame(0);

        auto issues = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
        if (issues.length > 0) {
            safeErr("Layout audit failed for ", spec.filename, ": ", issues[0].detail);
            return 2;
        }

        ubyte[] rgba;
        uint w, h;
        if (!shot.captureRgba(rgba, w, h)) {
            safeErr("Failed to capture framebuffer for ", spec.filename);
            return 3;
        }
        auto png = encodeRgbaToPng(rgba, w, h);
        write(buildPath(outDir, spec.filename), png);
    }

    safePrint("Rendered ", specs.length, " screenshots cleanly to ", outDir);
    return 0;
}

int main(string[] args) {
    installNativeTextMeasure();

    LeagueRecorderModel model;
    DuiApp app;
    model.initialize(app);
    scope (exit) model.shutdown();

    if (args.canFind("--smoke-test")) {
        auto sw = new SoftwareBackend(1160, 760);
        app.init((ref UiBuilder ui) => model.buildRoot(ui), sw);
        model.bindHostApp(app);

        foreach (dims; [[860, 580], [1160, 760]]) {
            app.resize(cast(float) dims[0], cast(float) dims[1]);
            foreach (page; [0, 1]) {
                model.activePage = page;
                app.frame(16f);
                auto issues = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
                if (issues.length > 0) {
                    safeErr(format("Smoke test layout issue at %dx%d page=%d: %s",
                        dims[0], dims[1], page, issues[0].detail));
                    return 2;
                }
            }
        }
        safePrint("league-recorder smoke test PASSED.");
        return 0;
    }

    foreach (i, arg; args) {
        if (arg == "--render-screenshots" && i + 1 < args.length) {
            // Generate missing thumbnails synchronously so screenshots show real video frames
            if (model.detectedFfmpeg.length) {
                import config : defaultThumbsDir;
                import recordings : generateThumbnailWithFfmpeg, thumbCachePath;
                string td = defaultThumbsDir();
                foreach (ref item; model.items) {
                    if (!item.thumbReady) {
                        string cp = thumbCachePath(td, item.filePath, item.mtimeUnix);
                        generateThumbnailWithFfmpeg(model.detectedFfmpeg, item.filePath, cp);
                    }
                }
                model.refreshRecordings(false);
            }
            app.init((ref UiBuilder ui) => model.buildRoot(ui), null);
            model.bindHostApp(app);
            return renderScreenshots(model, app, args[i + 1]);
        }
    }

    app.init((ref UiBuilder ui) => model.buildRoot(ui), null);
    model.bindHostApp(app);
    model.startWorkers();

    DesktopHostCallbacks hooks;
    hooks.onTick = (float dtMs) @trusted { model.onTick(dtMs); };
    hooks.onWheel = (float dy) @safe { model.onScrollWheel(dy); };
    hooks.onSystemThemeChanged = (ThemeMode m) @trusted { model.onSystemThemeChanged(m); };
    hooks.onShutdown = () @trusted { model.shutdown(); };

    return runDesktopWindow(app, APP_NAME, hooks, 1160, 760);
}
