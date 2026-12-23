module app_ui;

import app_essentials;
import config;
import dew;
import dew.icon;
import dew.layout : measureText;
import dui;
import dui.controls.text : boundTextField;
import dui.updates_diagnostics;
import recorder;
import recordings;
import std.algorithm : canFind, max, min;
import std.conv : to;
import std.datetime : Clock, SysTime;
import std.file : exists, mkdirRecurse;
import std.format : format;
import std.math : floor;
import std.path : baseName, buildPath;
import std.string : strip, toLower;
import theme_engine;
import ui_icons;
import worker;

enum APP_ID = "league-recorder";
enum APP_NAME = "League Recorder";
enum APP_VERSION = "0.2.2";
enum APP_REPO = "AMDphreak/league-recorder";

/// Truncates `text` with `...` so `measureText(...) <= maxWidthPx`.
string truncateTextToWidth(string text, float fontSize, bool bold, float maxWidthPx) @safe {
    if (text.length == 0 || maxWidthPx <= 0) return "";
    if (measureText(text, fontSize, bold) <= maxWidthPx) return text;
    if (measureText("...", fontSize, bold) >= maxWidthPx) return "...";

    size_t lo = 0;
    size_t hi = text.length;
    while (lo < hi) {
        size_t mid = (lo + hi + 1) / 2;
        string cand = text[0 .. mid] ~ "...";
        if (measureText(cand, fontSize, bold) <= maxWidthPx) {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }
    if (lo == 0) return "...";
    return text[0 .. lo] ~ "...";
}

struct LeagueRecorderModel {
    // Navigation & library state
    State!size_t activePage = State!size_t(0);       // 0 = Library, 1 = Settings
    State!size_t filterTab = State!size_t(0);        // 0 = All, 1 = Auto, 2 = Manual
    State!size_t viewModeIdx = State!size_t(0);      // 0 = Grid, 1 = List
    State!string searchQuery = State!string("");
    State!float libraryScrollY = State!float(0);
    State!float settingsScrollY = State!float(0);

    // Settings state
    State!string outputDirEdit = State!string("");
    State!string ffmpegPathEdit = State!string("");
    State!bool autoRecordEnabled = State!bool(true);
    State!size_t fpsIdx = State!size_t(0);           // 0 = 30 fps, 1 = 60 fps
    State!size_t lightPresetIdx = State!size_t(2);   // 0=leather-light, 1=paper, 2=day, 3=pastels-light
    State!size_t darkPresetIdx = State!size_t(2);    // 0=leather-dark, 1=oled, 2=dusk, 3=pastels-dark

    // Updates & Diagnostics state
    State!bool autoCheckUpdates = State!bool(true);
    State!bool verboseLogs = State!bool(false);
    State!string diagFeedback = State!string("");

    // Live runtime / dialog state
    State!int uiTick = State!int(0);
    State!bool deleteDialogOpen = State!bool(false);

    // Non-State runtime fields
    AppConfig cfg;
    AppEssentials essentials;
    ThemeEngineController themeCtrl;
    GameRecorder recorder;
    LeaguePoller poller;
    ThumbnailWorker thumbWorker;
    DuiApp* appRef;

    RecordingItem[] items;
    ubyte[] placeholderRgba;
    ColorRgba placeholderBg;
    ColorRgba placeholderAccent;

    string detectedFfmpeg;
    bool leagueRunning;
    string activeGameMode;
    string activePlayerName;
    bool manualRecording;
    bool autoRecording;
    SysTime recordingStartedAt;
    string activeRecMode;
    string activeRecGameMode;
    string activeRecPlayerName;
    string statusNotice;
    string errorNotice;
    string pendingDeletePath;
    string pendingDeleteTitle;
    int lastThumbCompleted = 0;

    private string configFilePath;
    private string thumbsDir;

    void initialize(
        ref DuiApp app,
        string customConfigPath = "",
        string customThumbsDir = "",
        bool initEssentials = true
    ) @trusted {
        appRef = &app;
        configFilePath = customConfigPath.length ? customConfigPath : defaultConfigPath();
        thumbsDir = customThumbsDir.length ? customThumbsDir : defaultThumbsDir();
        cfg = loadConfig(configFilePath);

        outputDirEdit = State!string(cfg.outputDir);
        ffmpegPathEdit = State!string(cfg.ffmpegPath);
        autoRecordEnabled = State!bool(cfg.autoRecord);
        fpsIdx = State!size_t(cfg.framerate == 60 ? 1 : 0);
        viewModeIdx = State!size_t(cfg.viewMode == "list" ? 1 : 0);
        autoCheckUpdates = State!bool(cfg.autoCheckUpdates);
        verboseLogs = State!bool(cfg.verboseLogging);

        lightPresetIdx = State!size_t(findPresetIndex(EngineScheme.light, cfg.lightPreset));
        darkPresetIdx = State!size_t(findPresetIndex(EngineScheme.dark, cfg.darkPreset));

        app.bind(activePage);
        app.bind(filterTab);
        app.bind(viewModeIdx);
        app.bind(searchQuery);
        app.bind(libraryScrollY);
        app.bind(settingsScrollY);
        app.bind(outputDirEdit);
        app.bind(ffmpegPathEdit);
        app.bind(autoRecordEnabled);
        app.bind(fpsIdx);
        app.bind(lightPresetIdx);
        app.bind(darkPresetIdx);
        app.bind(autoCheckUpdates);
        app.bind(verboseLogs);
        app.bind(diagFeedback);
        app.bind(uiTick);
        app.bind(deleteDialogOpen);

        themeCtrl.initDefaults(detectSystemThemeMode(), cfg.lightPreset, cfg.darkPreset);

        recorder = new GameRecorder(cfg.ffmpegPath, defaultFfmpegLogPath());
        detectedFfmpeg = recorder.resolvedFfmpegPath();

        if (initEssentials) {
            ensureEssentials();
        }
        refreshRecordings(false);
    }

    void bindHostApp(ref DuiApp app) @trusted @nogc nothrow {
        appRef = &app;
        themeCtrl.applyTo(app);
    }

    void ensureEssentials() @trusted {
        if (essentials !is null) return;
        BuildInfo info;
        info.appId = APP_ID;
        info.appName = APP_NAME;
        info.appVersion = APP_VERSION;
        info.buildId = APP_VERSION;
        info.toolkit = "D + dui / dew / tgc";
        info.repoSlug = APP_REPO;
        info.wingetId = "AMDphreak.LeagueRecorder";
        info.issuesUrl = "https://github.com/AMDphreak/league-recorder/issues";
        essentials = new AppEssentials(info, cfg.verboseLogging);
        essentials.setAutoCheck(cfg.autoCheckUpdates);

        auto selfPtr = &this;
        essentials.daemonStatusProvider = () @trusted {
            return format(
                "ffmpeg=%s, league=%s, recordings=%d",
                selfPtr.detectedFfmpeg.length ? "ready" : "missing",
                selfPtr.leagueRunning ? "in-game" : "idle",
                selfPtr.items.length
            );
        };
        essentials.onBeforeApplyUpdate = () @trusted {
            selfPtr.shutdown();
        };
        essentials.onRequestQuit = () @trusted {
            version (Windows) {
                import core.sys.windows.windows : PostQuitMessage;
                PostQuitMessage(0);
            }
        };
    }

    void startWorkers() @trusted {
        if (poller is null) {
            poller = new LeaguePoller();
            poller.start();
        }
        if (thumbWorker is null) {
            thumbWorker = new ThumbnailWorker();
            thumbWorker.start();
        }
        enqueueMissingThumbnails();
    }

    void shutdown() @trusted {
        if (poller !is null) {
            poller.stop();
        }
        if (thumbWorker !is null) {
            thumbWorker.stop();
        }
        if (recorder !is null && recorder.isRecording) {
            finalizeActiveRecording();
        }
    }

    void onTick(float dtMs) @trusted {
        if (themeCtrl.animating) {
            themeCtrl.tick(dtMs);
            if (appRef !is null) {
                themeCtrl.applyTo(*appRef);
                appRef.requestRebuild();
            }
        }

        // Persist viewMode or autoRecord changes made via segmented / switch controls
        string desiredView = viewModeIdx.value == 1 ? "list" : "grid";
        if (desiredView != cfg.viewMode) {
            cfg.viewMode = desiredView;
            saveConfig(cfg, configFilePath);
        }
        if (autoRecordEnabled.value != cfg.autoRecord) {
            cfg.autoRecord = autoRecordEnabled.value;
            saveConfig(cfg, configFilePath);
        }

        auto lpList = presetsForScheme(EngineScheme.light);
        if (lightPresetIdx.value < lpList.length && lpList[lightPresetIdx.value].id != cfg.lightPreset) {
            cfg.lightPreset = lpList[lightPresetIdx.value].id;
            themeCtrl.setLightPreset(cfg.lightPreset);
            if (appRef !is null) themeCtrl.applyTo(*appRef);
            saveConfig(cfg, configFilePath);
            refreshPlaceholderColors();
            bumpUi();
        }

        auto dpList = presetsForScheme(EngineScheme.dark);
        if (darkPresetIdx.value < dpList.length && dpList[darkPresetIdx.value].id != cfg.darkPreset) {
            cfg.darkPreset = dpList[darkPresetIdx.value].id;
            themeCtrl.setDarkPreset(cfg.darkPreset);
            if (appRef !is null) themeCtrl.applyTo(*appRef);
            saveConfig(cfg, configFilePath);
            refreshPlaceholderColors();
            bumpUi();
        }

        int desiredFps = fpsIdx.value == 1 ? 60 : 30;
        if (desiredFps != cfg.framerate) {
            cfg.framerate = desiredFps;
            saveConfig(cfg, configFilePath);
        }

        // Check completed background thumbnails
        if (thumbWorker !is null) {
            int doneCount = thumbWorker.completedTotal();
            if (doneCount != lastThumbCompleted) {
                lastThumbCompleted = doneCount;
                refreshRecordings(false);
                bumpUi();
            }
        }

        // Poll League status snapshot (POD copy from LeaguePoller)
        if (poller !is null) {
            auto snap = poller.readSnapshot();
            bool prevRunning = leagueRunning;
            string prevMode = activeGameMode;
            leagueRunning = snap.isRunning;
            activeGameMode = snap.gameMode;
            activePlayerName = snap.playerName;

            if (snap.isRunning) {
                if (cfg.autoRecord && !recorder.isRecording) {
                    beginRecording("auto", snap.gameMode, snap.playerName);
                } else if (prevRunning != snap.isRunning || prevMode != snap.gameMode) {
                    bumpUi();
                }
            } else {
                if (autoRecording && recorder.isRecording) {
                    finalizeActiveRecording();
                    statusNotice = "Match ended. Recording saved.";
                    bumpUi();
                } else if (prevRunning != snap.isRunning) {
                    bumpUi();
                }
            }
        }

        // Update elapsed recording clock every ~1s while recording
        if (recorder !is null && recorder.isRecording && dtMs >= 200.0f) {
            bumpUi();
        }
    }

    void toggleTheme() @trusted {
        themeCtrl.toggleMode();
        if (appRef !is null) {
            themeCtrl.applyTo(*appRef);
        }
        refreshPlaceholderColors();
        bumpUi();
    }

    void onSystemThemeChanged(ThemeMode mode) @trusted {
        themeCtrl.onSystemThemeChanged(mode);
        if (appRef !is null) {
            themeCtrl.applyTo(*appRef);
        }
        refreshPlaceholderColors();
        bumpUi();
    }

    void onScrollWheel(float deltaY) @safe {
        if (activePage.value == 0) {
            float next = libraryScrollY.value + deltaY;
            if (next < 0) next = 0;
            libraryScrollY = next;
        } else {
            float next = settingsScrollY.value + deltaY;
            if (next < 0) next = 0;
            settingsScrollY = next;
        }
    }

    void refreshRecordings(bool enqueueThumbs = true) @trusted {
        string dir = currentOutputDir();
        items = scanRecordings(dir, thumbsDir);
        refreshPlaceholderColors();
        if (enqueueThumbs) {
            enqueueMissingThumbnails();
        }
    }

    void enqueueMissingThumbnails() @trusted {
        if (thumbWorker is null || !detectedFfmpeg.length) return;
        foreach (ref item; items) {
            if (!item.thumbReady) {
                string cp = thumbCachePath(thumbsDir, item.filePath, item.mtimeUnix);
                thumbWorker.enqueue(detectedFfmpeg, item.filePath, cp);
            }
        }
    }

    void toggleManualRecording() @trusted {
        if (recorder.isRecording) {
            finalizeActiveRecording();
            statusNotice = "Recording saved.";
        } else {
            beginRecording("manual", activeGameMode, activePlayerName);
        }
        bumpUi();
    }

    private void beginRecording(string mode, string gameMode, string playerName) @trusted {
        errorNotice = "";
        string dir = currentOutputDir();
        string prefix = mode == "auto" ? "league_game" : "manual_record";
        auto now = Clock.currTime();
        string outPath = buildPath(dir, makeRecordingFilename(prefix, now));
        if (recorder.start(outPath, cfg.framerate)) {
            manualRecording = (mode == "manual");
            autoRecording = (mode == "auto");
            recordingStartedAt = now;
            activeRecMode = mode;
            activeRecGameMode = gameMode;
            activeRecPlayerName = playerName;
            statusNotice = "Recording to " ~ baseName(outPath);
            if (essentials !is null) {
                essentials.logger.info("Started " ~ mode ~ " recording: " ~ outPath);
            }
        } else {
            errorNotice = recorder.lastError;
            if (essentials !is null) {
                essentials.logger.error("Failed to start recording: " ~ errorNotice);
            }
        }
    }

    private void finalizeActiveRecording() @trusted {
        string path = recorder.outputPath;
        int dur = cast(int)(Clock.currTime() - recordingStartedAt).total!"seconds";
        if (dur < 0) dur = 0;
        bool ok = recorder.stop();
        if (!ok && recorder.lastError.length > 0) {
            errorNotice = recorder.lastError;
        }
        manualRecording = false;
        autoRecording = false;
        if (path.length && exists(path)) {
            writeRecordingMeta(path, activeRecMode, activeRecGameMode, activeRecPlayerName, dur);
        }
        refreshRecordings(true);
    }

    void saveRecordingSettings() @trusted {
        string editedOut = outputDirEdit.value.strip;
        if (editedOut.length == 0) editedOut = defaultRecordingsDir();
        cfg.outputDir = editedOut;
        cfg.ffmpegPath = ffmpegPathEdit.value.strip;
        cfg.autoRecord = autoRecordEnabled.value;
        cfg.framerate = fpsIdx.value == 1 ? 60 : 30;
        saveConfig(cfg, configFilePath);

        recorder.customFfmpegPath = cfg.ffmpegPath;
        detectedFfmpeg = recorder.resolvedFfmpegPath();
        outputDirEdit = cfg.outputDir;
        statusNotice = "Settings saved.";
        refreshRecordings(true);
        bumpUi();
    }

    void redetectFfmpeg() @trusted {
        recorder.customFfmpegPath = ffmpegPathEdit.value.strip;
        detectedFfmpeg = recorder.resolvedFfmpegPath();
        statusNotice = detectedFfmpeg.length
            ? "FFmpeg detected."
            : "FFmpeg not found. Install via: winget install Gyan.FFmpeg";
        enqueueMissingThumbnails();
        bumpUi();
    }

    void openRecordingsFolder() @trusted {
        string dir = currentOutputDir();
        try {
            if (!exists(dir)) mkdirRecurse(dir);
            revealInFolder(dir);
        } catch (Exception) {
        }
    }

    void confirmDelete(string path, string title) @safe {
        pendingDeletePath = path;
        pendingDeleteTitle = title;
        deleteDialogOpen = true;
    }

    void executePendingDelete() @trusted {
        if (pendingDeletePath.length) {
            deleteRecording(pendingDeletePath, thumbsDir);
            statusNotice = "Deleted " ~ baseName(pendingDeletePath);
        }
        pendingDeletePath = "";
        pendingDeleteTitle = "";
        deleteDialogOpen = false;
        refreshRecordings(false);
        bumpUi();
    }

    private string currentOutputDir() @safe {
        string v = outputDirEdit.value.strip;
        if (v.length > 0) return v;
        return cfg.outputDir.length ? cfg.outputDir : defaultRecordingsDir();
    }

    private size_t findPresetIndex(EngineScheme scheme, string id) @safe pure {
        auto list = presetsForScheme(scheme);
        foreach (i, p; list) {
            if (p.id == id) return i;
        }
        return 0;
    }

    private void refreshPlaceholderColors() @safe {
        auto c = themeCtrl.current.colors;
        if (placeholderRgba.length == 0
            || placeholderBg != c.groupedBackground
            || placeholderAccent != c.accent) {
            placeholderBg = c.groupedBackground;
            placeholderAccent = c.accent;
            placeholderRgba = makePlaceholderThumb(
                THUMB_WIDTH, THUMB_HEIGHT,
                c.groupedBackground, c.cardBorder, c.accent, c.onAccent
            );
        }
    }

    private void bumpUi() @safe {
        uiTick = uiTick.value + 1;
    }

    private RecordingItem[] filteredItems() @safe {
        RecordingItem[] res;
        string q = searchQuery.value.strip.toLower;
        foreach (ref item; items) {
            if (filterTab.value == 1 && item.mode != "auto") continue;
            if (filterTab.value == 2 && item.mode != "manual") continue;
            if (q.length > 0) {
                bool match = item.displayTitle.toLower.canFind(q)
                    || item.fileName.toLower.canFind(q)
                    || item.gameMode.toLower.canFind(q)
                    || item.playerName.toLower.canFind(q);
                if (!match) continue;
            }
            res ~= item;
        }
        return res;
    }

    // -----------------------------------------------------------------------
    // View Tree Builders
    // -----------------------------------------------------------------------

    Widget buildRoot(ref UiBuilder ui) @trusted {
        float vpW = (appRef !is null && appRef.dew.width > 0) ? appRef.dew.width : 1160f;
        float vpH = (appRef !is null && appRef.dew.height > 0) ? appRef.dew.height : 760f;
        refreshPlaceholderColors();

        auto topBar = buildTopBar();
        Widget body = activePage.value == 0
            ? buildLibraryPage(vpW, vpH)
            : buildSettingsPage(vpW, vpH);

        auto shell = hintSurface(
            VStack(
                topBar,
                Separator(false),
                body
            ).width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch),
            SurfaceRole.window
        );

        if (deleteDialogOpen.value) {
            auto selfPtr = &this;
            auto dlg = Dialog(
                deleteDialogOpen,
                "Delete Recording",
                Label("Permanently remove \"" ~ pendingDeleteTitle ~ "\" and its thumbnail?", LabelStyle.body).wrap(),
                StyledButton("Cancel", ButtonVariant.secondary, () @trusted {
                    selfPtr.deleteDialogOpen = false;
                }),
                StyledButton("Delete", ButtonVariant.destructive, () @trusted {
                    selfPtr.executePendingDelete();
                })
            );
            return Container(shell, dlg).width(Length.percent(100)).height(Length.percent(100));
        }

        return shell;
    }

    private Widget buildTopBar() @trusted {
        auto selfPtr = &this;
        const bool isRec = recorder !is null && recorder.isRecording;
        const bool isDark = themeCtrl.mode == ThemeMode.dark;

        auto navGroup = HStack(
            StyledButton("Library", ButtonVariant.segmented, () @trusted {
                selfPtr.activePage = 0;
            }, false, activePage.value == 0),
            StyledButton("Settings", ButtonVariant.segmented, () @trusted {
                selfPtr.activePage = 1;
            }, false, activePage.value == 1)
        ).spacing(4).height(32).alignItems(AlignItems.Center);

        auto statusComposite = buildStatusComposite();

        auto recordBtn = isRec
            ? StyledButton("Stop", ButtonVariant.destructive, () @trusted {
                selfPtr.toggleManualRecording();
            })
            : StyledButton("Record", ButtonVariant.accent, () @trusted {
                selfPtr.toggleManualRecording();
            });

        auto themeBtn = VectorIconButton(
            isDark ? &iconSun : &iconMoon,
            () @trusted { selfPtr.toggleTheme(); },
            ButtonVariant.bordered,
            false,
            30,
            16
        );

        return hintSurface(
            HStack(
                VectorIcon(&iconVideoCamera, 18),
                Label("League Recorder", LabelStyle.title3),
                Container().width(6).height(1),
                navGroup,
                Spacer(),
                statusComposite,
                recordBtn,
                themeBtn
            )
            .spacing(8)
            .paddingXY(14, 8)
            .width(Length.percent(100))
            .height(48)
            .alignItems(AlignItems.Center),
            SurfaceRole.toolbar,
            false
        );
    }

    /**
     * Compact composite control in the top bar summarizing both League Live Client status
     * and FFmpeg readiness side by side.
     */
    private Widget buildStatusComposite() @trusted {
        auto selfPtr = &this;
        const bool isRec = recorder !is null && recorder.isRecording;

        const(IconGlyph)* leagueDot = &iconDotMuted;
        string leagueTxt = "Idle";
        if (isRec) {
            leagueDot = &iconDotDanger;
            int elapsed = cast(int)(Clock.currTime() - recordingStartedAt).total!"seconds";
            if (elapsed < 0) elapsed = 0;
            leagueTxt = "REC " ~ formatDuration(elapsed);
        } else if (leagueRunning) {
            leagueDot = &iconDotSuccess;
            leagueTxt = activeGameMode.length ? activeGameMode : "In Game";
        }

        const bool ffReady = detectedFfmpeg.length > 0;
        const(IconGlyph)* ffDot = ffReady ? &iconDotSuccess : &iconDotWarning;
        string ffTxt = ffReady ? "FFmpeg" : "No FFmpeg";

        auto ffSegment = HStack(
            VectorIcon(ffDot, 9),
            Label(ffTxt, LabelStyle.secondary)
        ).spacing(5).alignItems(AlignItems.Center).onClick(() @trusted {
            selfPtr.activePage = 1;
        });

        auto composite = HStack(
            HStack(
                VectorIcon(leagueDot, 9),
                Label(leagueTxt, LabelStyle.secondary)
            ).spacing(5).alignItems(AlignItems.Center),
            hintSurface(Container().width(1).height(14), SurfaceRole.divider),
            ffSegment
        )
        .spacing(8)
        .paddingXY(10, 4)
        .height(30)
        .alignItems(AlignItems.Center);

        return hintSurface(composite, SurfaceRole.muted, true, 15);
    }

    private Widget buildLibraryPage(float vpW, float vpH) @trusted {
        auto selfPtr = &this;
        auto visible = filteredItems();

        Widget[] headerItems;
        if (recorder !is null && recorder.isRecording) {
            int elapsed = cast(int)(Clock.currTime() - recordingStartedAt).total!"seconds";
            headerItems ~= Alert(
                "Recording in progress (" ~ formatDuration(elapsed < 0 ? 0 : elapsed) ~ ")",
                baseName(recorder.outputPath),
                AlertVariant.success
            );
        } else if (errorNotice.length > 0) {
            headerItems ~= Alert("Recorder notice", errorNotice, AlertVariant.warning);
        } else if (detectedFfmpeg.length == 0) {
            headerItems ~= Alert(
                "FFmpeg not detected",
                "Install FFmpeg (winget install Gyan.FFmpeg) or set its path in Settings.",
                AlertVariant.warning
            );
        }

        auto filterSegs = HStack(
            StyledButton("All", ButtonVariant.segmented, () @trusted { selfPtr.filterTab = 0; }, false, filterTab.value == 0),
            StyledButton("Auto", ButtonVariant.segmented, () @trusted { selfPtr.filterTab = 1; }, false, filterTab.value == 1),
            StyledButton("Manual", ButtonVariant.segmented, () @trusted { selfPtr.filterTab = 2; }, false, filterTab.value == 2)
        ).spacing(4).padding(3).height(38).alignItems(AlignItems.Center);

        auto viewToggle = hintSurface(
            HStack(
                VectorIconButton(&iconGrid, () @trusted { selfPtr.viewModeIdx = 0; },
                    viewModeIdx.value == 0 ? ButtonVariant.secondary : ButtonVariant.plain, false, 28, 15),
                VectorIconButton(&iconList, () @trusted { selfPtr.viewModeIdx = 1; },
                    viewModeIdx.value == 1 ? ButtonVariant.secondary : ButtonVariant.plain, false, 28, 15)
            ).spacing(2).padding(2).height(32).alignItems(AlignItems.Center),
            SurfaceRole.muted, true, 6
        );

        auto toolbarRow = HStack(
            boundTextField(searchQuery, "Search recordings...").width(Length.init).height(32).flexGrow(1),
            hintSurface(filterSegs, SurfaceRole.muted, true, 6),
            viewToggle,
            VectorIconButton(&iconRefresh, () @trusted {
                selfPtr.refreshRecordings(true);
                selfPtr.statusNotice = "Library refreshed.";
                selfPtr.bumpUi();
            }, ButtonVariant.bordered, false, 32, 16),
            VectorIconButton(&iconFolder, () @trusted {
                selfPtr.openRecordingsFolder();
            }, ButtonVariant.bordered, false, 32, 16)
        ).spacing(8).height(38).width(Length.percent(100)).alignItems(AlignItems.Center);

        string countSummary = format("%d %s", visible.length, visible.length == 1 ? "recording" : "recordings");
        string rightHint = statusNotice.length > 0 ? statusNotice : currentOutputDir();
        float availSummaryW = max(180f, vpW - 220f);
        auto metaBar = HStack(
            Label(countSummary, LabelStyle.headline),
            Spacer(),
            Label(truncateTextToWidth(rightHint, 11, false, availSummaryW), LabelStyle.tertiary)
        ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center);

        // Estimate available scroll viewport height
        float fixedTop = 49f + 34f + 32f + 22f + 34f;
        if (headerItems.length > 0) fixedTop += 74f;
        float scrollH = max(200f, vpH - fixedTop);
        float innerW = max(320f, vpW - 48f);

        Widget[] scrollKids;
        if (visible.length == 0) {
            scrollKids ~= buildEmptyState();
        } else if (viewModeIdx.value == 0) {
            scrollKids ~= buildGridRows(visible, innerW);
        } else {
            scrollKids ~= buildListRows(visible, innerW);
        }

        auto scrollArea = ScrollView(scrollKids)
            .width(Length.percent(100))
            .height(scrollH)
            .scrollOffset(0, libraryScrollY.value)
            .spacing(12)
            .padding(2)
            .alignItems(AlignItems.Stretch);

        Widget[] pageKids;
        foreach (h; headerItems) pageKids ~= h;
        pageKids ~= toolbarRow;
        pageKids ~= metaBar;
        pageKids ~= scrollArea;

        return VStack(pageKids)
            .spacing(10)
            .padding(16)
            .width(Length.percent(100))
            .flexGrow(1)
            .alignItems(AlignItems.Stretch);
    }

    private Widget buildEmptyState() @trusted {
        auto selfPtr = &this;
        string heading = items.length == 0 ? "No recorded games yet" : "No matching recordings";
        string detail = items.length == 0
            ? "Start a League of Legends match to auto-record, or click Record in the top bar anytime."
            : "Try clearing the search filter or switching between All, Auto, and Manual.";

        return hintSurface(
            VStack(
                VectorIcon(&iconVideoCamera, 36),
                Label(heading, LabelStyle.title2),
                Label(detail, LabelStyle.secondary).wrap(),
                HStack(
                    StyledButton("Start Manual Recording", ButtonVariant.accent, () @trusted {
                        selfPtr.toggleManualRecording();
                    }),
                    StyledButton("Open Recordings Folder", ButtonVariant.bordered, () @trusted {
                        selfPtr.openRecordingsFolder();
                    })
                ).spacing(8).alignItems(AlignItems.Center)
            )
            .spacing(10)
            .padding(28)
            .width(Length.percent(100))
            .alignItems(AlignItems.Center),
            SurfaceRole.card,
            true
        );
    }

    private Widget[] buildGridRows(RecordingItem[] list, float innerW) @trusted {
        const float gap = 12f;
        int cols = 2;
        if (innerW >= 1260f) cols = 4;
        else if (innerW >= 880f) cols = 3;

        float cardW = floor((innerW - gap * (cols - 1)) / cols);
        if (cardW < 220f) cardW = 220f;
        float thumbW = floor(cardW - 24f);
        float thumbH = floor(thumbW * 9.0f / 16.0f);

        Widget[] rows;
        for (size_t i = 0; i < list.length; i += cols) {
            Widget[] rowCards;
            foreach (c; 0 .. cols) {
                if (i + c < list.length) {
                    rowCards ~= buildGridCard(list[i + c], cardW, thumbW, thumbH);
                }
            }
            rows ~= HStack(rowCards).spacing(gap).width(Length.percent(100)).alignItems(AlignItems.Stretch);
        }
        return rows;
    }

    private Widget buildGridCard(in RecordingItem item, float cardW, float thumbW, float thumbH) @trusted {
        auto selfPtr = &this;
        string path = item.filePath;
        string title = item.displayTitle;

        const(ubyte)[] px = item.thumbReady ? item.thumbRgba : placeholderRgba;
        uint srcW = item.thumbReady ? item.thumbW : THUMB_WIDTH;
        uint srcH = item.thumbReady ? item.thumbH : THUMB_HEIGHT;

        string badgeText = item.mode == "auto" ? "Auto" : (item.mode == "manual" ? "Manual" : "Video");
        BadgeVariant badgeVar = item.mode == "auto" ? BadgeVariant.accent : BadgeVariant.secondary;

        float textLimit = max(120f, cardW - 26f);
        float titleLimit = max(80f, textLimit - 78f);
        string fitTitle = truncateTextToWidth(item.displayTitle, 14, true, titleLimit);
        string fitSub = truncateTextToWidth(item.subtitle, 11, false, textLimit);

        auto cardInner = VStack(
            hintSurface(
                MeshView(px, srcW, srcH).width(thumbW).height(thumbH),
                SurfaceRole.muted,
                true,
                6
            ),
            HStack(
                Label(fitTitle, LabelStyle.title3).flexGrow(1),
                Badge(badgeText, badgeVar)
            ).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Center),
            Label(fitSub, LabelStyle.tertiary),
            HStack(
                StyledButton("Play", ButtonVariant.secondary, () @trusted {
                    playRecording(path);
                }),
                StyledButton("Folder", ButtonVariant.bordered, () @trusted {
                    revealInFolder(path);
                }),
                Spacer(),
                VectorIconButton(&iconTrash, () @trusted {
                    selfPtr.confirmDelete(path, title);
                }, ButtonVariant.plain, false, 28, 15)
            ).spacing(6).width(Length.percent(100)).alignItems(AlignItems.Center)
        ).spacing(8).padding(12).width(cardW).alignItems(AlignItems.Stretch);

        return hintSurface(cardInner, SurfaceRole.card, true);
    }

    private Widget[] buildListRows(RecordingItem[] list, float innerW) @trusted {
        auto selfPtr = &this;
        Widget[] rows;
        float textAvail = max(160f, innerW - 112f - 220f);
        float titleAvail = max(100f, textAvail - 76f);

        foreach (ref item; list) {
            string path = item.filePath;
            string title = item.displayTitle;
            const(ubyte)[] px = item.thumbReady ? item.thumbRgba : placeholderRgba;
            uint srcW = item.thumbReady ? item.thumbW : THUMB_WIDTH;
            uint srcH = item.thumbReady ? item.thumbH : THUMB_HEIGHT;

            string badgeText = item.mode == "auto" ? "Auto" : (item.mode == "manual" ? "Manual" : "Video");
            BadgeVariant badgeVar = item.mode == "auto" ? BadgeVariant.accent : BadgeVariant.secondary;

            auto row = HStack(
                hintSurface(
                    MeshView(px, srcW, srcH).width(112).height(63),
                    SurfaceRole.muted,
                    true,
                    6
                ),
                VStack(
                    HStack(
                        Label(truncateTextToWidth(item.displayTitle, 14, true, titleAvail), LabelStyle.title3),
                        Badge(badgeText, badgeVar)
                    ).spacing(8).alignItems(AlignItems.Center),
                    Label(truncateTextToWidth(item.subtitle, 12, false, textAvail), LabelStyle.secondary),
                    Label(truncateTextToWidth(item.fileName, 10, false, textAvail), LabelStyle.caption)
                ).spacing(3).flexGrow(1).alignItems(AlignItems.Stretch),
                HStack(
                    StyledButton("Play", ButtonVariant.secondary, () @trusted {
                        playRecording(path);
                    }),
                    StyledButton("Folder", ButtonVariant.bordered, () @trusted {
                        revealInFolder(path);
                    }),
                    VectorIconButton(&iconTrash, () @trusted {
                        selfPtr.confirmDelete(path, title);
                    }, ButtonVariant.plain, false, 28, 15)
                ).spacing(6).alignItems(AlignItems.Center)
            )
            .spacing(12)
            .padding(10)
            .width(Length.percent(100))
            .alignItems(AlignItems.Center);

            rows ~= hintSurface(row, SurfaceRole.card, true);
        }
        return rows;
    }

    private Widget buildSettingsPage(float vpW, float vpH) @trusted {
        auto selfPtr = &this;
        float scrollH = max(240f, vpH - 49f - 32f);
        float innerW = max(320f, vpW - 68f);

        // Card 1: Recording Settings
        string ffLabel = detectedFfmpeg.length
            ? "Detected: " ~ truncateTextToWidth(detectedFfmpeg, 11, false, max(200f, innerW - 90f))
            : "FFmpeg not found. Install via winget install Gyan.FFmpeg or specify full path above.";

        auto recCard = Card(
            CardHeader("Recording Settings", "Configure output storage, automatic detection, and FFmpeg."),
            Label("Recordings Folder", LabelStyle.headline),
            HStack(
                boundTextField(outputDirEdit, "Path to recordings folder").width(Length.init).height(32).flexGrow(1),
                StyledButton("Save", ButtonVariant.accent, () @trusted { selfPtr.saveRecordingSettings(); }),
                StyledButton("Open Folder", ButtonVariant.bordered, () @trusted { selfPtr.openRecordingsFolder(); })
            ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center),
            SwitchControl(autoRecordEnabled, "Automatically start and stop recording with League matches"),
            HStack(
                Label("Capture Framerate:", LabelStyle.headline),
                hintSurface(
                    HStack(
                        StyledButton("30 fps", ButtonVariant.segmented, () @trusted { selfPtr.fpsIdx = 0; }, false, fpsIdx.value == 0),
                        StyledButton("60 fps", ButtonVariant.segmented, () @trusted { selfPtr.fpsIdx = 1; }, false, fpsIdx.value == 1)
                    ).spacing(4).padding(3),
                    SurfaceRole.muted, true, 6
                )
            ).spacing(12).alignItems(AlignItems.Center),
            Label("FFmpeg Executable Override (optional)", LabelStyle.headline),
            HStack(
                boundTextField(ffmpegPathEdit, "Leave blank to auto-detect ffmpeg").width(Length.init).height(32).flexGrow(1),
                StyledButton("Re-detect", ButtonVariant.secondary, () @trusted { selfPtr.redetectFfmpeg(); })
            ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center),
            Label(ffLabel, LabelStyle.tertiary)
        );

        // Card 2: Appearance (HCI-Nerdz Theme Engine)
        auto lightPresets = presetsForScheme(EngineScheme.light);
        auto darkPresets = presetsForScheme(EngineScheme.dark);
        const(char)[][] lightNames;
        foreach (p; lightPresets) lightNames ~= p.doc.name;
        const(char)[][] darkNames;
        foreach (p; darkPresets) darkNames ~= p.doc.name;

        auto appearanceCard = Card(
            CardHeader("Appearance (Theme Engine)", "Powered by HCI-Nerdz/theme-engine. Follows OS theme automatically on change."),
            HStack(
                Label("Light Theme:", LabelStyle.headline).width(110),
                TabBar(lightNames, lightPresetIdx)
            ).spacing(10).alignItems(AlignItems.Center),
            HStack(
                Label("Dark Theme:", LabelStyle.headline).width(110),
                TabBar(darkNames, darkPresetIdx)
            ).spacing(10).alignItems(AlignItems.Center),
            HStack(
                Label("Active Mode:", LabelStyle.headline).width(110),
                Label(themeCtrl.mode == ThemeMode.dark ? "Dark" : "Light", LabelStyle.secondary),
                StyledButton("Toggle Light / Dark", ButtonVariant.bordered, () @trusted { selfPtr.toggleTheme(); })
            ).spacing(10).alignItems(AlignItems.Center)
        );

        // Cards 3-5: Standardized Updates & Diagnostics
        UpdatesDiagnosticsModel udModel;
        UpdatesDiagnosticsActions udActs;
        buildUpdatesDiagnostics(udModel, udActs, innerW);
        auto udSection = UpdatesDiagnosticsSection(udModel, udActs, autoCheckUpdates, verboseLogs);

        auto scroll = ScrollView(recCard, appearanceCard, udSection)
            .width(Length.percent(100))
            .height(scrollH)
            .scrollOffset(0, settingsScrollY.value)
            .spacing(12)
            .padding(2)
            .alignItems(AlignItems.Stretch);

        return VStack(scroll)
            .padding(16)
            .width(Length.percent(100))
            .flexGrow(1)
            .alignItems(AlignItems.Stretch);
    }

    private void buildUpdatesDiagnostics(
        out UpdatesDiagnosticsModel m,
        out UpdatesDiagnosticsActions acts,
        float innerW
    ) @trusted {
        if (essentials !is null) {
            auto snap = essentials.snapshot();
            if (snap.autoCheckEnabled != autoCheckUpdates.value) {
                essentials.setAutoCheck(autoCheckUpdates.value);
                cfg.autoCheckUpdates = autoCheckUpdates.value;
                saveConfig(cfg, configFilePath);
            }
            if (snap.verboseLogging != verboseLogs.value) {
                essentials.setVerboseLogging(verboseLogs.value);
                cfg.verboseLogging = verboseLogs.value;
                saveConfig(cfg, configFilePath);
            }

            float pathMax = max(180f, innerW - 190f);
            m.appName = snap.appName;
            m.currentVersion = snap.currentVersion;
            m.buildId = snap.buildId;
            m.installChannel = snap.installChannel;
            m.updatePolicy = snap.updatePolicy;
            m.updateStatus = snap.updateStatus;
            m.statusMessage = snap.statusMessage;
            m.latestVersion = snap.latestVersion;
            m.managedCommand = snap.managedCommand;
            m.releaseNotesUrl = snap.releaseNotesUrl;
            m.canApply = snap.canApply;
            m.busy = snap.busy;
            m.osVersion = snap.osVersion;
            m.toolkit = snap.toolkit;
            m.daemonStatus = snap.daemonStatus;
            m.configDir = truncateTextToWidth(snap.configDir, 12, false, pathMax);
            m.dataDir = truncateTextToWidth(snap.dataDir, 12, false, pathMax);
            m.executablePath = truncateTextToWidth(snap.executablePath, 12, false, pathMax);
            m.logFilePath = truncateTextToWidth(snap.logFilePath, 12, false, pathMax);
            m.logsDir = truncateTextToWidth(snap.logsDir, 12, false, pathMax);
            m.feedbackMessage = diagFeedback.value;

            auto selfPtr = &this;
            acts.onCheckForUpdates = () @trusted {
                auto s = selfPtr.essentials.checkForUpdates();
                selfPtr.statusNotice = s.statusMessage;
                selfPtr.bumpUi();
            };
            acts.onInstallUpdate = () @trusted {
                selfPtr.essentials.installUpdate();
            };
            acts.onOpenReleaseNotes = () @trusted {
                import std.process : browse;
                auto s = selfPtr.essentials.snapshot();
                if (s.releaseNotesUrl.length) browse(s.releaseNotesUrl);
            };
            acts.onCopyDebugInfo = () @trusted {
                bool ok = selfPtr.essentials.copyDebugInfo();
                selfPtr.diagFeedback = ok
                    ? "Copied redacted debug report to clipboard."
                    : "Clipboard unavailable.";
            };
            acts.onExportDebugDump = () @trusted {
                string p = selfPtr.essentials.exportDebugDumpFile();
                selfPtr.diagFeedback = "Exported debug dump to " ~ p;
            };
            acts.onOpenLogFile = () @trusted { selfPtr.essentials.openLogFile(); };
            acts.onOpenLogsFolder = () @trusted { selfPtr.essentials.openLogsFolder(); };
            acts.onSendFeedback = () @trusted {
                import std.process : browse;
                browse("https://github.com/AMDphreak/league-recorder/issues");
            };
        } else {
            m.appName = APP_NAME;
            m.currentVersion = APP_VERSION;
            m.buildId = APP_VERSION;
            m.osVersion = "Desktop";
            m.toolkit = "D + dui / dew / tgc";
            m.configDir = configFilePath;
            m.logFilePath = defaultFfmpegLogPath();
            m.logsDir = configFilePath;
        }
    }
}

unittest {
    import dew.inspect : auditLayout;
    import std.file : rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    string dir = buildPath(tempDir(), "league-recorder-ui-test-" ~ randomUUID().toString());
    scope (exit) {
        if (exists(dir)) rmdirRecurse(dir);
    }
    string vidsDir = buildPath(dir, "videos");
    string thumbsDir = buildPath(dir, "thumbs");
    mkdirRecurse(vidsDir);

    // Seed sample recordings so Grid, List, and Settings all render populated content
    import std.file : write;
    string f1 = buildPath(vidsDir, "league_game_2026-12-01_14-05-09.mp4");
    string f2 = buildPath(vidsDir, "manual_record_2026-12-01_15-20-11.mp4");
    write(f1, "sample1");
    write(f2, "sample2");
    writeRecordingMeta(f1, "auto", "CLASSIC", "SummonerOneWithAVeryLongNameThatShouldEllipsizeCleanly", 1842);
    writeRecordingMeta(f2, "manual", "", "", 95);

    AppConfig cfg;
    cfg.outputDir = vidsDir;
    string cfgPath = buildPath(dir, "config.json");
    saveConfig(cfg, cfgPath);

    LeagueRecorderModel model;
    DuiApp app;
    model.initialize(app, cfgPath, thumbsDir, true);
    auto sw = new SoftwareBackend(1160, 760);
    app.init((ref UiBuilder ui) => model.buildRoot(ui), sw);
    model.bindHostApp(app);

    foreach (dims; [[860, 580], [1160, 760], [1440, 900]]) {
        app.resize(cast(float) dims[0], cast(float) dims[1]);
        foreach (page; [0, 1]) {
            model.activePage = page;
            if (page == 0) {
                model.viewModeIdx = 0;
                app.frame(16f);
                auto issuesGrid = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
                assert(issuesGrid.length == 0, format("Grid layout issue at %dx%d: %s", dims[0], dims[1], issuesGrid.length ? issuesGrid[0].detail : ""));

                model.viewModeIdx = 1;
                app.frame(16f);
                auto issuesList = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
                assert(issuesList.length == 0, format("List layout issue at %dx%d: %s", dims[0], dims[1], issuesList.length ? issuesList[0].detail : ""));
            } else {
                app.frame(16f);
                auto issuesSettings = auditLayout(app.dew.ui.store, app.dew.root, app.dew.list);
                assert(issuesSettings.length == 0, format("Settings layout issue at %dx%d: %s", dims[0], dims[1], issuesSettings.length ? issuesSettings[0].detail : ""));
            }
        }
    }

    model.toggleTheme();
    app.frame(250f);
    assert(app.dew.list.cmds.length > 0);
}
