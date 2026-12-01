import config;
import core.atomic : atomicLoad, atomicStore;
import core.thread : Thread;
import core.time : seconds;
import dlangui;
import league_sdk;
import recorder;
import std.algorithm : canFind;
import std.conv : to;
import std.datetime : Clock;
import std.file : exists, mkdirRecurse;
import std.format : format;
import std.path : baseName, buildPath;
import std.string : strip;

mixin APP_ENTRY_POINT;

/**
 * Main UI Frame for League Recorder.
 */
class MainFrame : VerticalLayout {
    private LeagueClient _league;
    private GameRecorder _recorder;
    private AppConfig _config;
    private TextWidget _titleText;
    private TextWidget _statusText;
    private TextWidget _detailText;
    private TextWidget _ffmpegText;
    private EditLine _outputDirEdit;
    private CheckBox _autoRecordCheck;
    private Button _recordBtn;
    private shared bool _shuttingDown = false;
    private bool _manualRecording = false;
    private bool _autoRecording = false;

    this(bool startPolling = true) {
        super("MainFrame");
        _config = loadConfig();
        _league = new LeagueClient();
        _recorder = new GameRecorder(_config.ffmpegPath, defaultFfmpegLogPath());

        layoutWidth = FILL_PARENT;
        layoutHeight = FILL_PARENT;
        padding = Rect(16, 16, 16, 16);

        _titleText = new TextWidget("TitleText", "League Recorder"d);
        _titleText.fontSize = 20;
        _titleText.fontWeight = 700;
        _titleText.margins = Rect(0, 0, 0, 10);
        addChild(_titleText);

        _statusText = new TextWidget("StatusText", "Status: Waiting for League of Legends game..."d);
        _statusText.fontSize = 15;
        _statusText.margins = Rect(0, 0, 0, 6);
        addChild(_statusText);

        _detailText = new TextWidget("DetailText", "Ready. Games on https://127.0.0.1:2999 will auto-record."d);
        _detailText.margins = Rect(0, 0, 0, 12);
        addChild(_detailText);

        string ffPath = _recorder.resolvedFfmpegPath();
        dstring ffStatus = ffPath.length > 0
            ? ("FFmpeg: Ready (" ~ ffPath ~ ")").to!dstring
            : "FFmpeg: Not found (run: winget install Gyan.FFmpeg)"d;
        _ffmpegText = new TextWidget("FfmpegText", ffStatus);
        _ffmpegText.margins = Rect(0, 0, 0, 12);
        addChild(_ffmpegText);

        auto dirLabel = new TextWidget("DirLabel", "Recordings folder:"d);
        dirLabel.margins = Rect(0, 0, 0, 4);
        addChild(dirLabel);

        auto dirRow = new HorizontalLayout("DirRow");
        dirRow.layoutWidth = FILL_PARENT;
        dirRow.margins = Rect(0, 0, 0, 12);

        _outputDirEdit = new EditLine("OutputDirEdit", _config.outputDir.to!dstring);
        _outputDirEdit.layoutWidth = FILL_PARENT;
        dirRow.addChild(_outputDirEdit);

        auto saveDirBtn = new Button("SaveDirBtn", "Save"d);
        saveDirBtn.margins = Rect(8, 0, 0, 0);
        saveDirBtn.click = delegate(Widget src) {
            this.handleSaveSettings();
            return true;
        };
        dirRow.addChild(saveDirBtn);

        auto openDirBtn = new Button("OpenDirBtn", "Open Folder"d);
        openDirBtn.margins = Rect(8, 0, 0, 0);
        openDirBtn.click = delegate(Widget src) {
            this.handleOpenFolder();
            return true;
        };
        dirRow.addChild(openDirBtn);

        addChild(dirRow);

        _autoRecordCheck = new CheckBox("AutoRecordCheck", "Automatically record when a League game starts"d);
        _autoRecordCheck.checked = _config.autoRecord;
        _autoRecordCheck.margins = Rect(0, 0, 0, 16);
        _autoRecordCheck.checkChange = delegate(Widget src, bool checked) {
            _config.autoRecord = checked;
            saveConfig(_config);
            return true;
        };
        addChild(_autoRecordCheck);

        _recordBtn = new Button("RecordBtn", "Start Manual Recording"d);
        _recordBtn.layoutWidth = FILL_PARENT;
        _recordBtn.click = delegate(Widget src) {
            this.handleManualToggle();
            return true;
        };
        addChild(_recordBtn);

        if (startPolling) {
            auto t = new Thread(&pollLeague);
            t.isDaemon = true;
            t.start();
        }
    }

    private string currentOutputDir() {
        string edited = _outputDirEdit.text.to!string.strip;
        if (edited.length > 0) {
            return edited;
        }
        return _config.outputDir.length > 0 ? _config.outputDir : defaultRecordingsDir();
    }

    final void handleSaveSettings() {
        _config.outputDir = currentOutputDir();
        _config.autoRecord = _autoRecordCheck.checked;
        if (saveConfig(_config)) {
            _detailText.text = ("Saved settings. Output: " ~ _config.outputDir).to!dstring;
        } else {
            _detailText.text = "Failed to save settings."d;
        }
    }

    final void handleOpenFolder() {
        string dir = currentOutputDir();
        try {
            if (!exists(dir)) {
                mkdirRecurse(dir);
            }
            Platform.instance.showInFileManager(dir);
        } catch (Exception e) {
            _detailText.text = ("Could not open folder: " ~ e.msg).to!dstring;
        }
    }

    final void handleManualToggle() {
        if (_recorder.isRecording) {
            string savedPath = _recorder.outputPath;
            bool ok = _recorder.stop();
            _manualRecording = false;
            _autoRecording = false;
            _recordBtn.text = "Start Manual Recording"d;
            _statusText.text = "Status: Waiting for League of Legends game..."d;
            if (ok) {
                _detailText.text = ("Saved recording: " ~ baseName(savedPath)).to!dstring;
            } else {
                _detailText.text = ("Stopped with warning: " ~ _recorder.lastError).to!dstring;
            }
            return;
        }

        string outDir = currentOutputDir();
        string fullPath = buildPath(outDir, makeRecordingFilename("manual_record", Clock.currTime()));
        if (_recorder.start(fullPath, _config.framerate)) {
            _manualRecording = true;
            _autoRecording = false;
            _recordBtn.text = "Stop Recording"d;
            _statusText.text = "Status: Recording (Manual)"d;
            _detailText.text = ("Recording to: " ~ baseName(fullPath)).to!dstring;
        } else {
            _detailText.text = _recorder.lastError.to!dstring;
        }
    }

    final void shutdown() {
        atomicStore(_shuttingDown, true);
        if (_recorder.isRecording) {
            _recorder.stop();
        }
        _manualRecording = false;
        _autoRecording = false;
    }

    private void pollLeague() {
        while (!atomicLoad(_shuttingDown)) {
            try {
                auto info = _league.getGameInfo();

                if (!atomicLoad(_shuttingDown)) {
                    _statusText.executeInUiThread(() {
                        if (atomicLoad(_shuttingDown)) {
                            return;
                        }

                        if (info.isRunning) {
                            string modeLabel = info.gameMode.length > 0 ? info.gameMode : "In Progress";
                            if (_manualRecording && _recorder.isRecording) {
                                _statusText.text = ("Status: Recording (Manual) - " ~ modeLabel).to!dstring;
                            } else if (_config.autoRecord && !_recorder.isRecording) {
                                string outDir = currentOutputDir();
                                string fullPath = buildPath(outDir, makeRecordingFilename("league_game", Clock.currTime()));
                                if (_recorder.start(fullPath, _config.framerate)) {
                                    _autoRecording = true;
                                    _manualRecording = false;
                                    _recordBtn.text = "Stop Recording"d;
                                    _statusText.text = ("Status: Recording (Auto) - " ~ modeLabel).to!dstring;
                                    _detailText.text = ("Recording to: " ~ baseName(fullPath)).to!dstring;
                                } else {
                                    _statusText.text = ("Status: Game Detected (" ~ modeLabel ~ ")").to!dstring;
                                    _detailText.text = _recorder.lastError.to!dstring;
                                }
                            } else if (_autoRecording && _recorder.isRecording) {
                                _statusText.text = ("Status: Recording (Auto) - " ~ modeLabel).to!dstring;
                            } else {
                                _statusText.text = ("Status: Game In Progress (" ~ modeLabel ~ ")").to!dstring;
                            }
                        } else {
                            // Never stop a user-initiated manual recording when no game is running
                            if (_autoRecording && _recorder.isRecording) {
                                string savedPath = _recorder.outputPath;
                                _recorder.stop();
                                _autoRecording = false;
                                _recordBtn.text = "Start Manual Recording"d;
                                _detailText.text = ("Game ended. Saved: " ~ baseName(savedPath)).to!dstring;
                            }
                            if (!_manualRecording || !_recorder.isRecording) {
                                _manualRecording = false;
                                _statusText.text = "Status: Waiting for League of Legends game..."d;
                            }
                        }
                    });
                }
            } catch (Exception) {
                // Keep polling thread alive across transient errors
            }

            Thread.sleep(seconds(5));
        }
    }
}

/**
 * Application Entry
 */
extern (C) int UIAppMain(string[] args) {
    bool smokeTest = args.canFind("--smoke-test");

    auto window = Platform.instance.createWindow(
        "League Recorder"d,
        null,
        WindowFlag.Resizable,
        560,
        320
    );
    auto frame = new MainFrame(!smokeTest);
    window.mainWidget = frame;
    window.onClose = delegate() {
        frame.shutdown();
    };

    if (smokeTest) {
        frame.shutdown();
        window.close();
        return 0;
    }

    window.show();
    return Platform.instance.enterMessageLoop();
}
