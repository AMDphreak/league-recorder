module config;

import std.file : exists, mkdirRecurse, readText, write;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : buildPath, dirName;
import std.process : environment;
import std.string : strip;

struct AppConfig {
    string outputDir;
    string ffmpegPath;
    bool autoRecord = true;
    int framerate = 30;
}

/**
 * Returns the default directory for saved recordings.
 */
string defaultRecordingsDir() {
    version (Windows) {
        string userProfile = environment.get("USERPROFILE", "");
        if (userProfile.length > 0) {
            return buildPath(userProfile, "Videos", "League Recorder");
        }
        return buildPath(".", "recordings");
    } else {
        string home = environment.get("HOME", ".");
        return buildPath(home, "Videos", "League Recorder");
    }
}

/**
 * Returns the default path for persistent application configuration.
 */
string defaultConfigPath() {
    version (Windows) {
        string localAppData = environment.get("LOCALAPPDATA", "");
        if (localAppData.length > 0) {
            return buildPath(localAppData, "LeagueRecorder", "config.json");
        }
        return "league-recorder.config.json";
    } else {
        string xdg = environment.get("XDG_CONFIG_HOME", "");
        if (xdg.length > 0) {
            return buildPath(xdg, "league-recorder", "config.json");
        }
        string home = environment.get("HOME", ".");
        return buildPath(home, ".config", "league-recorder", "config.json");
    }
}

/**
 * Returns the default path for ffmpeg log output.
 */
string defaultFfmpegLogPath() {
    version (Windows) {
        string localAppData = environment.get("LOCALAPPDATA", "");
        if (localAppData.length > 0) {
            return buildPath(localAppData, "LeagueRecorder", "ffmpeg.log");
        }
        return "ffmpeg.log";
    } else {
        return buildPath(dirName(defaultConfigPath()), "ffmpeg.log");
    }
}

/**
 * Returns a fresh AppConfig populated with safe defaults.
 */
AppConfig defaultConfig() {
    AppConfig cfg;
    cfg.outputDir = defaultRecordingsDir();
    cfg.ffmpegPath = "";
    cfg.autoRecord = true;
    cfg.framerate = 30;
    return cfg;
}

/**
 * Loads application configuration from disk, falling back to defaults on missing or invalid data.
 */
AppConfig loadConfig(string path = defaultConfigPath()) {
    AppConfig cfg = defaultConfig();
    if (!exists(path)) {
        return cfg;
    }

    try {
        auto root = parseJSON(readText(path));
        if (root.type != JSONType.object) {
            return cfg;
        }
        if (auto p = "outputDir" in root) {
            if (p.type == JSONType.string && p.str.strip.length > 0) {
                cfg.outputDir = p.str.strip;
            }
        }
        if (auto p = "ffmpegPath" in root) {
            if (p.type == JSONType.string) {
                cfg.ffmpegPath = p.str.strip;
            }
        }
        if (auto p = "autoRecord" in root) {
            if (p.type == JSONType.true_) {
                cfg.autoRecord = true;
            } else if (p.type == JSONType.false_) {
                cfg.autoRecord = false;
            }
        }
        if (auto p = "framerate" in root) {
            if (p.type == JSONType.integer && p.integer >= 10 && p.integer <= 120) {
                cfg.framerate = cast(int) p.integer;
            }
        }
    } catch (Exception) {
        // Fall back to defaults on malformed config
    }

    return cfg;
}

/**
 * Saves application configuration to disk as formatted JSON.
 */
bool saveConfig(const AppConfig cfg, string path = defaultConfigPath()) {
    try {
        string parent = dirName(path);
        if (parent.length > 0 && parent != "." && !exists(parent)) {
            mkdirRecurse(parent);
        }

        JSONValue root = JSONValue.emptyObject;
        root["outputDir"] = JSONValue(cfg.outputDir.length > 0 ? cfg.outputDir : defaultRecordingsDir());
        root["ffmpegPath"] = JSONValue(cfg.ffmpegPath);
        root["autoRecord"] = JSONValue(cfg.autoRecord);
        root["framerate"] = JSONValue(cfg.framerate >= 10 && cfg.framerate <= 120 ? cfg.framerate : 30);

        write(path, root.toPrettyString() ~ "\n");
        return true;
    } catch (Exception) {
        return false;
    }
}

unittest {
    import std.file : rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    string dir = buildPath(tempDir(), "league-recorder-cfg-test-" ~ randomUUID().toString());
    scope (exit) {
        if (exists(dir)) {
            rmdirRecurse(dir);
        }
    }

    string cfgPath = buildPath(dir, "config.json");
    auto missing = loadConfig(cfgPath);
    assert(missing.autoRecord == true);
    assert(missing.framerate == 30);
    assert(missing.outputDir.length > 0);

    AppConfig custom;
    custom.outputDir = buildPath(dir, "videos");
    custom.ffmpegPath = "C:\\tools\\ffmpeg.exe";
    custom.autoRecord = false;
    custom.framerate = 60;

    assert(saveConfig(custom, cfgPath));
    auto loaded = loadConfig(cfgPath);
    assert(loaded.outputDir == custom.outputDir);
    assert(loaded.ffmpegPath == custom.ffmpegPath);
    assert(loaded.autoRecord == false);
    assert(loaded.framerate == 60);

    // Malformed JSON should gracefully fall back to defaults
    write(cfgPath, "{not valid json");
    auto fallback = loadConfig(cfgPath);
    assert(fallback.autoRecord == true);
    assert(fallback.framerate == 30);
}
