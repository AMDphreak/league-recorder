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
    string viewMode = "grid";
    string lightPreset = "day";
    string darkPreset = "dusk";
    bool autoCheckUpdates = true;
    bool verboseLogging = false;
}

/**
 * Returns the default directory for saved recordings.
 */
string defaultRecordingsDir() @safe {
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
string defaultConfigPath() @safe {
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
string defaultFfmpegLogPath() @safe {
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
 * Returns the default cache directory for generated recording thumbnails.
 */
string defaultThumbsDir() @safe {
    version (Windows) {
        string localAppData = environment.get("LOCALAPPDATA", "");
        if (localAppData.length > 0) {
            return buildPath(localAppData, "LeagueRecorder", "thumbs");
        }
        return buildPath(".", "thumbs");
    } else {
        string xdgCache = environment.get("XDG_CACHE_HOME", "");
        if (xdgCache.length > 0) {
            return buildPath(xdgCache, "league-recorder", "thumbs");
        }
        string home = environment.get("HOME", ".");
        return buildPath(home, ".cache", "league-recorder", "thumbs");
    }
}

/**
 * Returns a fresh AppConfig populated with safe defaults.
 */
AppConfig defaultConfig() @safe {
    AppConfig cfg;
    cfg.outputDir = defaultRecordingsDir();
    cfg.ffmpegPath = "";
    cfg.autoRecord = true;
    cfg.framerate = 30;
    cfg.viewMode = "grid";
    cfg.lightPreset = "day";
    cfg.darkPreset = "dusk";
    cfg.autoCheckUpdates = true;
    cfg.verboseLogging = false;
    return cfg;
}

private bool readBoolField(JSONValue root, string key, bool fallback) @safe {
    if (auto p = key in root) {
        if (p.type == JSONType.true_) return true;
        if (p.type == JSONType.false_) return false;
    }
    return fallback;
}

private string readStringField(JSONValue root, string key, string fallback, bool allowEmpty = false) @safe {
    if (auto p = key in root) {
        if (p.type == JSONType.string) {
            string s = p.str.strip;
            if (allowEmpty || s.length > 0) return s;
        }
    }
    return fallback;
}

/**
 * Loads application configuration from disk, falling back to defaults on missing or invalid data.
 */
AppConfig loadConfig(string path = defaultConfigPath()) @safe {
    AppConfig cfg = defaultConfig();
    if (!exists(path)) {
        return cfg;
    }

    try {
        auto root = parseJSON(readText(path));
        if (root.type != JSONType.object) {
            return cfg;
        }
        cfg.outputDir = readStringField(root, "outputDir", cfg.outputDir, false);
        cfg.ffmpegPath = readStringField(root, "ffmpegPath", cfg.ffmpegPath, true);
        cfg.autoRecord = readBoolField(root, "autoRecord", cfg.autoRecord);
        if (auto p = "framerate" in root) {
            if (p.type == JSONType.integer && p.integer >= 10 && p.integer <= 120) {
                cfg.framerate = cast(int) p.integer;
            }
        }
        string vm = readStringField(root, "viewMode", cfg.viewMode, false);
        if (vm == "grid" || vm == "list") {
            cfg.viewMode = vm;
        }
        cfg.lightPreset = readStringField(root, "lightPreset", cfg.lightPreset, false);
        cfg.darkPreset = readStringField(root, "darkPreset", cfg.darkPreset, false);
        cfg.autoCheckUpdates = readBoolField(root, "autoCheckUpdates", cfg.autoCheckUpdates);
        cfg.verboseLogging = readBoolField(root, "verboseLogging", cfg.verboseLogging);
    } catch (Exception) {
        // Fall back to defaults on malformed config
    }

    return cfg;
}

/**
 * Saves application configuration to disk as formatted JSON.
 */
bool saveConfig(const AppConfig cfg, string path = defaultConfigPath()) @safe {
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
        root["viewMode"] = JSONValue((cfg.viewMode == "grid" || cfg.viewMode == "list") ? cfg.viewMode : "grid");
        root["lightPreset"] = JSONValue(cfg.lightPreset.length > 0 ? cfg.lightPreset : "day");
        root["darkPreset"] = JSONValue(cfg.darkPreset.length > 0 ? cfg.darkPreset : "dusk");
        root["autoCheckUpdates"] = JSONValue(cfg.autoCheckUpdates);
        root["verboseLogging"] = JSONValue(cfg.verboseLogging);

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
    assert(missing.viewMode == "grid");
    assert(missing.lightPreset == "day");
    assert(missing.darkPreset == "dusk");
    assert(missing.outputDir.length > 0);

    AppConfig custom;
    custom.outputDir = buildPath(dir, "videos");
    custom.ffmpegPath = "C:\\tools\\ffmpeg.exe";
    custom.autoRecord = false;
    custom.framerate = 60;
    custom.viewMode = "list";
    custom.lightPreset = "leather-light";
    custom.darkPreset = "oled";
    custom.autoCheckUpdates = false;
    custom.verboseLogging = true;

    assert(saveConfig(custom, cfgPath));
    auto loaded = loadConfig(cfgPath);
    assert(loaded.outputDir == custom.outputDir);
    assert(loaded.ffmpegPath == custom.ffmpegPath);
    assert(loaded.autoRecord == false);
    assert(loaded.framerate == 60);
    assert(loaded.viewMode == "list");
    assert(loaded.lightPreset == "leather-light");
    assert(loaded.darkPreset == "oled");
    assert(loaded.autoCheckUpdates == false);
    assert(loaded.verboseLogging == true);

    // Malformed JSON should gracefully fall back to defaults
    write(cfgPath, "{not valid json");
    auto fallback = loadConfig(cfgPath);
    assert(fallback.autoRecord == true);
    assert(fallback.framerate == 30);
    assert(fallback.viewMode == "grid");
}
