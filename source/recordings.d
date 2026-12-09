module recordings;

import dew.display_list : ColorRgba;
import std.algorithm : canFind, sort;
import std.datetime : SysTime;
import std.digest.sha : sha256Of, toHexString;
import std.file : SpanMode, dirEntries, exists, getSize, isDir, isFile, mkdirRecurse, read, readText, remove, rename, timeLastModified, write;
import std.format : format;
import std.json : JSONType, JSONValue, parseJSON;
import std.path : baseName, buildPath, dirName, extension, stripExtension;
import std.process : Config, browse, pipe, spawnProcess, wait;
import std.stdio : File;
import std.string : startsWith, strip, toLower;

enum uint THUMB_WIDTH = 320;
enum uint THUMB_HEIGHT = 180;

struct RecordingItem {
    string filePath;
    string fileName;
    string displayTitle;
    string subtitle;
    string mode = "imported"; // "auto", "manual", "imported"
    string gameMode;
    string playerName;
    long fileSizeBytes;
    long mtimeUnix;
    int durationSeconds = -1;
    bool thumbReady;
    ubyte[] thumbRgba;
    uint thumbW = THUMB_WIDTH;
    uint thumbH = THUMB_HEIGHT;
}

string metadataPathFor(string videoPath) @safe pure {
    return videoPath ~ ".meta.json";
}

bool writeRecordingMeta(
    string videoPath,
    string mode,
    string gameMode,
    string playerName,
    int durationSeconds
) @safe {
    try {
        JSONValue root = JSONValue.emptyObject;
        root["mode"] = JSONValue(mode.length ? mode : "manual");
        root["gameMode"] = JSONValue(gameMode);
        root["playerName"] = JSONValue(playerName);
        root["durationSeconds"] = JSONValue(durationSeconds);
        write(metadataPathFor(videoPath), root.toPrettyString() ~ "\n");
        return true;
    } catch (Exception) {
        return false;
    }
}

void readRecordingMeta(
    string videoPath,
    out string mode,
    out string gameMode,
    out string playerName,
    out int durationSeconds
) @safe {
    mode = "";
    gameMode = "";
    playerName = "";
    durationSeconds = -1;

    string metaPath = metadataPathFor(videoPath);
    if (!exists(metaPath)) return;

    try {
        auto root = parseJSON(readText(metaPath));
        if (root.type != JSONType.object) return;
        if (auto p = "mode" in root) {
            if (p.type == JSONType.string) mode = p.str.strip;
        }
        if (auto p = "gameMode" in root) {
            if (p.type == JSONType.string) gameMode = p.str.strip;
        }
        if (auto p = "playerName" in root) {
            if (p.type == JSONType.string) playerName = p.str.strip;
        }
        if (auto p = "durationSeconds" in root) {
            if (p.type == JSONType.integer) durationSeconds = cast(int) p.integer;
        }
    } catch (Exception) {
    }
}

string formatFileSize(long bytes) @safe pure {
    if (bytes < 1024) return format("%d B", bytes);
    if (bytes < 1024 * 1024) return format("%.1f KB", bytes / 1024.0);
    if (bytes < 1024L * 1024L * 1024L) return format("%.1f MB", bytes / (1024.0 * 1024.0));
    return format("%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0));
}

string formatDuration(int secs) @safe pure {
    if (secs < 0) return "";
    int h = secs / 3600;
    int m = (secs % 3600) / 60;
    int s = secs % 60;
    if (h > 0) return format("%d:%02d:%02d", h, m, s);
    return format("%02d:%02d", m, s);
}

string formatTimestamp(long unixSec) @safe {
    try {
        auto st = SysTime.fromUnixTime(unixSec);
        return format("%04d-%02d-%02d %02d:%02d", st.year, cast(int) st.month, st.day, st.hour, st.minute);
    } catch (Exception) {
        return "";
    }
}

private string buildDisplayTitle(string fileName, string mode, string gameMode, string playerName) @safe {
    if (gameMode.length > 0 && playerName.length > 0) {
        return gameMode ~ " — " ~ playerName;
    }
    if (gameMode.length > 0) {
        return gameMode ~ " Match";
    }
    if (mode == "manual" || fileName.toLower.startsWith("manual_record")) {
        return "Manual Recording";
    }
    if (mode == "auto" || fileName.toLower.startsWith("league_game")) {
        return "League Match";
    }
    return stripExtension(fileName);
}

private bool isVideoExtension(string ext) @safe pure {
    string lower = ext.toLower;
    return lower == ".mp4" || lower == ".mkv" || lower == ".webm";
}

RecordingItem[] scanRecordings(string dir, string thumbsDir = "") @trusted {
    RecordingItem[] items;
    if (!dir.length || !exists(dir) || !isDir(dir)) {
        return items;
    }

    try {
        foreach (entry; dirEntries(dir, SpanMode.shallow)) {
            if (!entry.isFile) continue;
            string name = baseName(entry.name);
            if (!isVideoExtension(extension(name))) continue;

            RecordingItem item;
            item.filePath = entry.name;
            item.fileName = name;
            item.fileSizeBytes = cast(long) getSize(entry.name);
            item.mtimeUnix = timeLastModified(entry.name).toUnixTime();

            string metaMode, metaGameMode, metaPlayer;
            int metaDur;
            readRecordingMeta(entry.name, metaMode, metaGameMode, metaPlayer, metaDur);
            if (metaMode.length > 0) {
                item.mode = metaMode;
            } else if (name.toLower.startsWith("league_game")) {
                item.mode = "auto";
            } else if (name.toLower.startsWith("manual_record")) {
                item.mode = "manual";
            } else {
                item.mode = "imported";
            }
            item.gameMode = metaGameMode;
            item.playerName = metaPlayer;
            item.durationSeconds = metaDur;
            item.displayTitle = buildDisplayTitle(name, item.mode, item.gameMode, item.playerName);

            string ts = formatTimestamp(item.mtimeUnix);
            string sz = formatFileSize(item.fileSizeBytes);
            string dur = formatDuration(item.durationSeconds);
            if (dur.length > 0) {
                item.subtitle = ts ~ " · " ~ dur ~ " · " ~ sz;
            } else {
                item.subtitle = ts ~ " · " ~ sz;
            }

            if (thumbsDir.length > 0) {
                string cp = thumbCachePath(thumbsDir, item.filePath, item.mtimeUnix);
                ubyte[] px;
                uint w, h;
                if (loadCachedThumb(cp, px, w, h)) {
                    item.thumbReady = true;
                    item.thumbRgba = px;
                    item.thumbW = w;
                    item.thumbH = h;
                }
            }

            items ~= item;
        }
    } catch (Exception) {
    }

    items.sort!((a, b) => a.mtimeUnix > b.mtimeUnix);
    return items;
}

string thumbCachePath(string thumbsDir, string videoPath, long mtimeUnix) @safe pure {
    auto hash = sha256Of(format("%s|%d", videoPath, mtimeUnix)).toHexString().idup.toLower;
    return buildPath(thumbsDir, hash[0 .. 24] ~ ".lrthumb");
}

private void writeLe32(ubyte[] dst, uint v) @safe @nogc pure nothrow {
    dst[0] = cast(ubyte)(v & 0xFF);
    dst[1] = cast(ubyte)((v >> 8) & 0xFF);
    dst[2] = cast(ubyte)((v >> 16) & 0xFF);
    dst[3] = cast(ubyte)((v >> 24) & 0xFF);
}

private uint readLe32(const(ubyte)[] src) @safe @nogc pure nothrow {
    return cast(uint) src[0]
        | (cast(uint) src[1] << 8)
        | (cast(uint) src[2] << 16)
        | (cast(uint) src[3] << 24);
}

bool writeCachedThumb(string cachePath, const(ubyte)[] rgba, uint w, uint h) @safe {
    if (w == 0 || h == 0 || rgba.length < cast(size_t) w * h * 4) return false;
    try {
        string parent = dirName(cachePath);
        if (parent.length > 0 && parent != "." && !exists(parent)) {
            mkdirRecurse(parent);
        }
        size_t pxBytes = cast(size_t) w * h * 4;
        ubyte[] buf;
        buf.length = 12 + pxBytes;
        buf[0] = 'L';
        buf[1] = 'R';
        buf[2] = 'T';
        buf[3] = 'H';
        writeLe32(buf[4 .. 8], w);
        writeLe32(buf[8 .. 12], h);
        buf[12 .. $] = rgba[0 .. pxBytes];

        string tmpPath = cachePath ~ ".tmp";
        write(tmpPath, buf);
        rename(tmpPath, cachePath);
        return true;
    } catch (Exception) {
        return false;
    }
}

bool loadCachedThumb(string cachePath, out ubyte[] rgba, out uint w, out uint h) @trusted {
    if (!cachePath.length || !exists(cachePath)) return false;
    try {
        auto data = cast(ubyte[]) read(cachePath);
        if (data.length < 12) return false;
        if (data[0] != 'L' || data[1] != 'R' || data[2] != 'T' || data[3] != 'H') return false;
        w = readLe32(data[4 .. 8]);
        h = readLe32(data[8 .. 12]);
        if (w == 0 || h == 0 || w > 1920 || h > 1080) return false;
        size_t need = cast(size_t) w * h * 4;
        if (data.length < 12 + need) return false;
        rgba = data[12 .. 12 + need];
        return true;
    } catch (Exception) {
        return false;
    }
}

private bool extractRawFrameWithFfmpeg(
    string ffmpegBin,
    string videoPath,
    string seekTime,
    uint w,
    uint h,
    out ubyte[] rgba
) @trusted {
    size_t expected = cast(size_t) w * h * 4;
    string vf = format("scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d", w, h, w, h);
    string[] args = [
        ffmpegBin,
        "-y",
        "-hide_banner",
        "-loglevel", "error",
        "-ss", seekTime,
        "-i", videoPath,
        "-frames:v", "1",
        "-vf", vf,
        "-f", "rawvideo",
        "-pix_fmt", "rgba",
        "-"
    ];

    try {
        auto outPipe = pipe();
        File errNul;
        version (Windows) {
            errNul = File("NUL", "w");
        } else {
            errNul = File("/dev/null", "w");
        }
        auto pid = spawnProcess(args, File.init, outPipe.writeEnd, errNul, null, Config.suppressConsole);
        outPipe.writeEnd.close();

        ubyte[] collected;
        collected.reserve(expected);
        ubyte[16384] chunk;
        while (true) {
            auto slice = outPipe.readEnd.rawRead(chunk[]);
            if (slice.length == 0) break;
            collected ~= slice;
            if (collected.length >= expected + 65536) break;
        }
        outPipe.readEnd.close();
        int exitCode = wait(pid);
        if (exitCode == 0 && collected.length >= expected) {
            rgba = collected[0 .. expected];
            return true;
        }
    } catch (Exception) {
    }
    return false;
}

bool generateThumbnailWithFfmpeg(
    string ffmpegBin,
    string videoPath,
    string cachePath,
    uint w = THUMB_WIDTH,
    uint h = THUMB_HEIGHT
) @safe {
    if (!ffmpegBin.length || !exists(videoPath)) return false;
    if (exists(cachePath)) return true;

    ubyte[] rgba;
    if (!extractRawFrameWithFfmpeg(ffmpegBin, videoPath, "00:00:02", w, h, rgba)) {
        if (!extractRawFrameWithFfmpeg(ffmpegBin, videoPath, "00:00:00", w, h, rgba)) {
            return false;
        }
    }
    return writeCachedThumb(cachePath, rgba, w, h);
}

/**
 * Generates a crisp 16:9 placeholder RGBA thumbnail with subtle frame border and play badge.
 */
ubyte[] makePlaceholderThumb(uint w, uint h, ColorRgba bg, ColorRgba border, ColorRgba accent, ColorRgba fg) @safe pure {
    ubyte[] px;
    if (w == 0 || h == 0) return px;
    px.length = cast(size_t) w * h * 4;

    void putPx(uint x, uint y, ColorRgba c) {
        if (x >= w || y >= h) return;
        size_t idx = (cast(size_t) y * w + x) * 4;
        px[idx + 0] = c.r;
        px[idx + 1] = c.g;
        px[idx + 2] = c.b;
        px[idx + 3] = c.a;
    }

    foreach (y; 0 .. h) {
        foreach (x; 0 .. w) {
            bool isEdge = (x == 0 || y == 0 || x + 1 == w || y + 1 == h);
            putPx(x, y, isEdge ? border : bg);
        }
    }

    // Center circular badge
    int cx = cast(int)(w / 2);
    int cy = cast(int)(h / 2);
    int rad = cast(int)(h / 5);
    if (rad < 10) rad = 10;
    int r2 = rad * rad;
    foreach (dy; -rad .. rad + 1) {
        foreach (dx; -rad .. rad + 1) {
            if (dx * dx + dy * dy <= r2) {
                putPx(cast(uint)(cx + dx), cast(uint)(cy + dy), accent);
            }
        }
    }

    // Play triangle inside circle
    int triHalfH = rad / 2;
    int triLeft = cx - rad / 4;
    int triRight = cx + rad / 2;
    int triSpan = triRight - triLeft;
    if (triSpan > 0) {
        foreach (x; triLeft .. triRight + 1) {
            float t = cast(float)(x - triLeft) / triSpan;
            int halfY = cast(int)((1.0f - t) * triHalfH);
            foreach (y; cy - halfY .. cy + halfY + 1) {
                putPx(cast(uint) x, cast(uint) y, fg);
            }
        }
    }

    return px;
}

bool playRecording(string videoPath) @trusted {
    if (!exists(videoPath)) return false;
    try {
        version (Windows) {
            import core.sys.windows.windows : SW_SHOWNORMAL, ShellExecuteW;
            import std.utf : toUTF16z;

            auto res = cast(size_t) ShellExecuteW(null, "open"w.ptr, toUTF16z(videoPath), null, null, SW_SHOWNORMAL);
            return res > 32;
        } else {
            browse(videoPath);
            return true;
        }
    } catch (Exception) {
        return false;
    }
}

bool revealInFolder(string path) @trusted {
    if (!path.length || !exists(path)) return false;
    try {
        version (Windows) {
            import core.sys.windows.windows : SW_SHOWNORMAL, ShellExecuteW;
            import std.utf : toUTF16z;

            if (isDir(path)) {
                auto res = cast(size_t) ShellExecuteW(null, "open"w.ptr, toUTF16z(path), null, null, SW_SHOWNORMAL);
                return res > 32;
            }
            string arg = "/select,\"" ~ path ~ "\"";
            auto res = cast(size_t) ShellExecuteW(null, "open"w.ptr, "explorer.exe"w.ptr, toUTF16z(arg), null, SW_SHOWNORMAL);
            return res > 32;
        } else version (OSX) {
            if (isDir(path)) {
                spawnProcess(["open", path], File.init, File.init, File.init, null, Config.suppressConsole);
            } else {
                spawnProcess(["open", "-R", path], File.init, File.init, File.init, null, Config.suppressConsole);
            }
            return true;
        } else {
            browse(isDir(path) ? path : dirName(path));
            return true;
        }
    } catch (Exception) {
        return false;
    }
}

bool deleteRecording(string videoPath, string thumbsDir) @safe {
    if (!videoPath.length) return false;
    try {
        if (exists(videoPath)) {
            long mtime = timeLastModified(videoPath).toUnixTime();
            if (thumbsDir.length > 0) {
                string cp = thumbCachePath(thumbsDir, videoPath, mtime);
                if (exists(cp)) remove(cp);
            }
            remove(videoPath);
        }
        string mp = metadataPathFor(videoPath);
        if (exists(mp)) remove(mp);
        return true;
    } catch (Exception) {
        return false;
    }
}

unittest {
    import recorder : findFfmpeg;
    import std.file : rmdirRecurse, tempDir;
    import std.uuid : randomUUID;

    string dir = buildPath(tempDir(), "league-recorder-lib-test-" ~ randomUUID().toString());
    scope (exit) {
        if (exists(dir)) rmdirRecurse(dir);
    }
    string vidsDir = buildPath(dir, "videos");
    string thumbsDir = buildPath(dir, "thumbs");
    mkdirRecurse(vidsDir);

    // Placeholder thumbnail check
    auto ph = makePlaceholderThumb(160, 90, ColorRgba.rgb(20, 20, 24), ColorRgba.rgb(40, 40, 46), ColorRgba.rgb(80, 120, 220), ColorRgba.rgb(255, 255, 255));
    assert(ph.length == 160 * 90 * 4);

    // .lrthumb encode/decode round-trip
    string cacheP = thumbCachePath(thumbsDir, buildPath(vidsDir, "sample.mp4"), 123456);
    assert(writeCachedThumb(cacheP, ph, 160, 90));
    ubyte[] decoded;
    uint dw, dh;
    assert(loadCachedThumb(cacheP, decoded, dw, dh));
    assert(dw == 160 && dh == 90);
    assert(decoded == ph);

    // Sidecar metadata + scanRecordings
    string fakeMp4 = buildPath(vidsDir, "league_game_2026-12-01_14-05-09.mp4");
    write(fakeMp4, "dummy-video-bytes");
    assert(writeRecordingMeta(fakeMp4, "auto", "ARAM", "Faker", 1345));

    auto scanned = scanRecordings(vidsDir, thumbsDir);
    assert(scanned.length == 1);
    assert(scanned[0].mode == "auto");
    assert(scanned[0].gameMode == "ARAM");
    assert(scanned[0].playerName == "Faker");
    assert(scanned[0].durationSeconds == 1345);
    assert(scanned[0].displayTitle == "ARAM — Faker");
    assert(scanned[0].subtitle.canFind("22:25"));

    // Real ffmpeg thumbnail extraction test when ffmpeg is installed
    string ff = findFfmpeg();
    if (ff.length > 0) {
        string realMp4 = buildPath(vidsDir, "manual_record_real.mp4");
        string realThumb = buildPath(thumbsDir, "real.lrthumb");
        string[] genArgs = [
            ff, "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc=size=320x180:rate=15",
            "-t", "1", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            realMp4
        ];
        auto p = spawnProcess(genArgs, File.init, File.init, File.init, null, Config.suppressConsole);
        assert(wait(p) == 0);
        assert(generateThumbnailWithFfmpeg(ff, realMp4, realThumb, 160, 90));
        ubyte[] realPx;
        uint rw, rh;
        assert(loadCachedThumb(realThumb, realPx, rw, rh));
        assert(rw == 160 && rh == 90 && realPx.length == 160 * 90 * 4);
    }

    assert(deleteRecording(fakeMp4, thumbsDir));
    assert(!exists(fakeMp4));
    assert(!exists(metadataPathFor(fakeMp4)));
}
