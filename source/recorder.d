module recorder;

import core.thread : Thread;
import core.time : msecs;
import std.algorithm : canFind;
import std.conv : to;
import std.datetime : SysTime;
import std.file : SpanMode, dirEntries, exists, isFile, mkdirRecurse, thisExePath;
import std.format : format;
import std.path : buildPath, dirName, pathSeparator;
import std.process : Config, Pid, Pipe, environment, kill, pipe, spawnProcess, tryWait, wait;
import std.stdio : File;
import std.string : split, strip, toLower;

/**
 * Generates a Windows-safe MP4 filename with a timestamp.
 */
string makeRecordingFilename(string prefix, SysTime now) {
    return format(
        "%s_%04d-%02d-%02d_%02d-%02d-%02d.mp4",
        prefix,
        now.year,
        cast(int) now.month,
        now.day,
        now.hour,
        now.minute,
        now.second
    );
}

/**
 * Resolves the path to an ffmpeg executable, searching custom path, app directory,
 * PATH, and common Windows package manager locations (WinGet, Chocolatey, Scoop).
 */
string findFfmpeg(string customPath = null) {
    string cleaned = customPath.strip;
    if (cleaned.length > 0 && exists(cleaned) && isFile(cleaned)) {
        return cleaned;
    }

    version (Windows) {
        enum exeName = "ffmpeg.exe";
    } else {
        enum exeName = "ffmpeg";
    }

    // 1. Next to the application executable (supports bundled ffmpeg)
    try {
        string bundled = buildPath(dirName(thisExePath()), exeName);
        if (exists(bundled) && isFile(bundled)) {
            return bundled;
        }
    } catch (Exception) {
    }

    // 2. Search PATH
    string pathEnv = environment.get("PATH", "");
    foreach (dir; pathEnv.split(pathSeparator)) {
        string d = dir.strip;
        if (d.length == 0) continue;
        string candidate = buildPath(d, exeName);
        if (exists(candidate) && isFile(candidate)) {
            return candidate;
        }
    }

    // 3. Common Windows install directories (WinGet, Chocolatey, Scoop, manual C:\ffmpeg)
    version (Windows) {
        string localAppData = environment.get("LOCALAPPDATA", "");
        string userProfile = environment.get("USERPROFILE", "");

        string[] directCandidates = [
            localAppData.length ? buildPath(localAppData, "Microsoft", "WinGet", "Links", "ffmpeg.exe") : "",
            `C:\ffmpeg\bin\ffmpeg.exe`,
            `C:\ProgramData\chocolatey\bin\ffmpeg.exe`,
            userProfile.length ? buildPath(userProfile, "scoop", "shims", "ffmpeg.exe") : ""
        ];

        foreach (candidate; directCandidates) {
            if (candidate.length > 0 && exists(candidate) && isFile(candidate)) {
                return candidate;
            }
        }

        if (localAppData.length > 0) {
            string wingetPkgs = buildPath(localAppData, "Microsoft", "WinGet", "Packages");
            if (exists(wingetPkgs)) {
                try {
                    foreach (pkg; dirEntries(wingetPkgs, SpanMode.shallow)) {
                        if (!pkg.isDir) continue;
                        if (!pkg.name.toLower.canFind("ffmpeg")) continue;
                        foreach (entry; dirEntries(pkg.name, "ffmpeg.exe", SpanMode.depth)) {
                            if (entry.isFile) {
                                return entry.name;
                            }
                        }
                    }
                } catch (Exception) {
                }
            }
        }
    } else version (OSX) {
        foreach (candidate; ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]) {
            if (exists(candidate) && isFile(candidate)) {
                return candidate;
            }
        }
    }

    return "";
}

/**
 * Builds the ffmpeg CLI arguments for screen recording.
 */
string[] buildFfmpegArgs(string ffmpegBin, string outputPath, int framerate = 30) {
    int fps = (framerate >= 10 && framerate <= 120) ? framerate : 30;
    version (Windows) {
        return [
            ffmpegBin,
            "-y",
            "-hide_banner",
            "-loglevel", "warning",
            "-f", "gdigrab",
            "-framerate", fps.to!string,
            "-i", "desktop",
            "-c:v", "libx264",
            "-preset", "ultrafast",
            "-crf", "23",
            "-pix_fmt", "yuv420p",
            "-movflags", "+faststart",
            outputPath
        ];
    } else version (OSX) {
        return [
            ffmpegBin,
            "-y",
            "-hide_banner",
            "-loglevel", "warning",
            "-f", "avfoundation",
            "-framerate", fps.to!string,
            "-i", "Capture screen 0:none",
            "-c:v", "libx264",
            "-preset", "ultrafast",
            "-crf", "23",
            "-pix_fmt", "yuv420p",
            "-movflags", "+faststart",
            outputPath
        ];
    } else {
        return [
            ffmpegBin,
            "-y",
            "-hide_banner",
            "-loglevel", "warning",
            "-f", "x11grab",
            "-framerate", fps.to!string,
            "-i", ":0.0",
            "-c:v", "libx264",
            "-preset", "ultrafast",
            "-crf", "23",
            "-pix_fmt", "yuv420p",
            outputPath
        ];
    }
}

/**
 * Manages video recording via external ffmpeg process.
 */
class GameRecorder {
    private Pipe _stdinPipe;
    private Pid _pid;
    private bool _isRecording = false;
    private string _outputPath;
    private string _lastError;
    private string _customFfmpegPath;
    private string _logPath;

    this(string customFfmpegPath = "", string logPath = "") {
        _customFfmpegPath = customFfmpegPath;
        _logPath = logPath;
    }

    @property bool isRecording() {
        if (_isRecording && _pid !is null) {
            try {
                auto st = tryWait(_pid);
                if (st.terminated) {
                    _isRecording = false;
                    _pid = null;
                    if (st.status != 0) {
                        _lastError = format("FFmpeg exited unexpectedly (code %d)", st.status);
                    }
                }
            } catch (Exception) {
                _isRecording = false;
                _pid = null;
            }
        }
        return _isRecording;
    }

    @property string outputPath() const { return _outputPath; }
    @property string lastError() const { return _lastError; }
    @property void customFfmpegPath(string path) { _customFfmpegPath = path; }

    string resolvedFfmpegPath() const {
        return findFfmpeg(_customFfmpegPath);
    }

    /**
     * Starts screen recording to the given output file path.
     * Returns true on success; sets lastError on failure.
     */
    bool start(string outputFilePath, int framerate = 30) {
        if (isRecording) {
            return true;
        }

        _lastError = "";
        string ffmpegBin = findFfmpeg(_customFfmpegPath);
        if (ffmpegBin.length == 0) {
            _lastError = "FFmpeg not found. Install it with: winget install Gyan.FFmpeg";
            return false;
        }

        string[] args = buildFfmpegArgs(ffmpegBin, outputFilePath, framerate);
        return startWithArgs(args, outputFilePath);
    }

    /**
     * Starts an ffmpeg process with explicit arguments (used internally and in tests).
     */
    bool startWithArgs(string[] args, string outputFilePath) {
        if (isRecording) {
            return true;
        }

        _lastError = "";
        _outputPath = outputFilePath;

        try {
            string parent = dirName(outputFilePath);
            if (parent.length > 0 && parent != "." && !exists(parent)) {
                mkdirRecurse(parent);
            }

            _stdinPipe = pipe();

            File outFile;
            File errFile;
            if (_logPath.length > 0) {
                string logDir = dirName(_logPath);
                if (logDir.length > 0 && logDir != "." && !exists(logDir)) {
                    mkdirRecurse(logDir);
                }
                outFile = File(_logPath, "a");
                errFile = outFile;
            } else {
                version (Windows) {
                    outFile = File("NUL", "w");
                    errFile = File("NUL", "w");
                } else {
                    outFile = File("/dev/null", "w");
                    errFile = File("/dev/null", "w");
                }
            }

            _pid = spawnProcess(
                args,
                _stdinPipe.readEnd,
                outFile,
                errFile,
                null,
                Config.suppressConsole
            );
            _stdinPipe.readEnd.close();
            _isRecording = true;
            return true;
        } catch (Exception e) {
            _lastError = "Failed to start recording: " ~ e.msg;
            _isRecording = false;
            _pid = null;
            return false;
        }
    }

    private void closeStdinSafe() {
        if (_stdinPipe.writeEnd.isOpen) {
            try {
                _stdinPipe.writeEnd.close();
            } catch (Exception) {
            }
        }
    }

    /**
     * Gracefully stops the current recording, forcing termination if ffmpeg hangs.
     */
    bool stop(int timeoutMs = 5000) {
        if (!_isRecording || _pid is null) {
            _isRecording = false;
            return true;
        }

        bool cleanExit = false;
        try {
            if (_stdinPipe.writeEnd.isOpen) {
                _stdinPipe.writeEnd.writeln("q");
                _stdinPipe.writeEnd.flush();
                _stdinPipe.writeEnd.close();
            }

            int waited = 0;
            while (waited < timeoutMs) {
                auto st = tryWait(_pid);
                if (st.terminated) {
                    cleanExit = (st.status == 0);
                    if (!cleanExit) {
                        _lastError = format("FFmpeg exited with code %d", st.status);
                    }
                    _pid = null;
                    _isRecording = false;
                    return cleanExit;
                }
                Thread.sleep(msecs(50));
                waited += 50;
            }

            // Timed out waiting for graceful exit; terminate forcefully
            kill(_pid);
            wait(_pid);
            _lastError = "FFmpeg did not exit cleanly within timeout and was terminated.";
        } catch (Exception e) {
            _lastError = "Error stopping recorder: " ~ e.msg;
            if (_pid !is null) {
                try {
                    kill(_pid);
                    wait(_pid);
                } catch (Exception) {
                }
            }
        } finally {
            closeStdinSafe();
            _pid = null;
            _isRecording = false;
        }

        return cleanExit;
    }
}

unittest {
    import std.datetime : DateTime;
    import std.file : getSize, rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    // Filename formatting test (no illegal Windows characters like ':')
    auto dt = SysTime(DateTime(2026, 12, 1, 14, 5, 9));
    string fname = makeRecordingFilename("league_game", dt);
    assert(fname == "league_game_2026-12-01_14-05-09.mp4");
    assert(!fname.canFind(":"));

    // FFmpeg args test
    auto args = buildFfmpegArgs("ffmpeg.exe", `C:\Videos\out.mp4`, 60);
    assert(args[0] == "ffmpeg.exe");
    assert(args[$ - 1] == `C:\Videos\out.mp4`);
    assert(args.canFind("60"));

    // Test missing ffmpeg error handling
    auto badRec = new GameRecorder(`Z:\nonexistent\path\to\missing-ffmpeg.exe`);
    // If system ffmpeg exists, findFfmpeg falls back to system; verify start fails cleanly when binary doesn't exist
    auto failRec = new GameRecorder();
    assert(!failRec.startWithArgs([`Z:\definitely-does-not-exist-ffmpeg.exe`], `Z:\out.mp4`));
    assert(!failRec.isRecording);
    assert(failRec.lastError.length > 0);

    // If ffmpeg is available on this machine, run a real headless recording smoke test with lavfi synthetic video
    string ff = findFfmpeg();
    if (ff.length > 0) {
        string dir = buildPath(tempDir(), "league-recorder-rec-test-" ~ randomUUID().toString());
        scope (exit) {
            if (exists(dir)) {
                rmdirRecurse(dir);
            }
        }
        string outFile = buildPath(dir, "smoke.mp4");
        auto rec = new GameRecorder(ff);
        string[] syntheticArgs = [
            ff, "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "color=c=blue:s=320x240:r=15",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            outFile
        ];
        assert(rec.startWithArgs(syntheticArgs, outFile), rec.lastError);
        assert(rec.isRecording);
        Thread.sleep(msecs(1200));
        bool stoppedCleanly = rec.stop(5000);
        assert(stoppedCleanly, rec.lastError);
        assert(!rec.isRecording);
        assert(exists(outFile));
        assert(getSize(outFile) > 0);
    }
}
