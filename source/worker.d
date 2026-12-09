module worker;

import core.atomic : atomicLoad, atomicOp, atomicStore;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : msecs;
import league_sdk;
import recordings : generateThumbnailWithFfmpeg;
import std.algorithm : min;

/**
 * Thread-safe POD snapshot of the League Live Client Data poll result.
 * Uses fixed-size buffers so no GC-allocated pointers cross threads under `tgc`.
 */
struct PollSnapshot {
    bool isRunning = false;
    string gameMode;
    string playerName;
    double gameTimeSeconds = 0.0;
    ulong sequence = 0;
}

private struct SharedPollBuffer {
    bool isRunning;
    char[64] gameModeBuf;
    size_t gameModeLen;
    char[64] playerNameBuf;
    size_t playerNameLen;
    double gameTimeSeconds = 0.0;
    ulong sequence;
}

private void copyIntoFixed(string src, char[] dst, out size_t len) @nogc nothrow {
    len = min(src.length, dst.length);
    if (len > 0) {
        dst[0 .. len] = src[0 .. len];
    }
}

final class LeaguePoller {
    private Mutex _mu;
    private SharedPollBuffer _buf;
    private Thread _thread;
    private shared bool _stop = false;
    private string _baseUrl;

    this(string baseUrl = "https://127.0.0.1:2999/liveclientdata/") {
        _mu = new Mutex();
        _baseUrl = baseUrl;
    }

    void start() {
        if (_thread !is null) return;
        atomicStore(_stop, false);
        _thread = new Thread(&runLoop);
        _thread.isDaemon = true;
        _thread.start();
    }

    void stop() {
        atomicStore(_stop, true);
        if (_thread !is null) {
            try {
                _thread.join(false);
            } catch (Exception) {
            }
            _thread = null;
        }
    }

    PollSnapshot readSnapshot() {
        PollSnapshot snap;
        _mu.lock();
        scope (exit) _mu.unlock();
        snap.isRunning = _buf.isRunning;
        if (_buf.gameModeLen > 0) {
            snap.gameMode = _buf.gameModeBuf[0 .. _buf.gameModeLen].idup;
        }
        if (_buf.playerNameLen > 0) {
            snap.playerName = _buf.playerNameBuf[0 .. _buf.playerNameLen].idup;
        }
        snap.gameTimeSeconds = _buf.gameTimeSeconds;
        snap.sequence = _buf.sequence;
        return snap;
    }

    private void runLoop() {
        auto client = new LeagueClient(_baseUrl, 1500);
        while (!atomicLoad(_stop)) {
            auto info = client.getGameInfo();
            {
                _mu.lock();
                scope (exit) _mu.unlock();
                _buf.isRunning = info.isRunning;
                copyIntoFixed(info.gameMode, _buf.gameModeBuf[], _buf.gameModeLen);
                copyIntoFixed(info.activePlayerName, _buf.playerNameBuf[], _buf.playerNameLen);
                _buf.gameTimeSeconds = info.gameTimeSeconds;
                _buf.sequence++;
            }

            // Sleep in short slices so stop() responds promptly without waiting 3s
            foreach (_; 0 .. 30) {
                if (atomicLoad(_stop)) break;
                Thread.sleep(msecs(100));
            }
        }
    }
}

private struct PodThumbJob {
    char[512] ffmpegBin;
    size_t ffmpegLen;
    char[512] videoPath;
    size_t videoLen;
    char[512] cachePath;
    size_t cacheLen;
}

/**
 * Background thumbnail generator using POD job records + Mutex for tgc safety.
 */
final class ThumbnailWorker {
    private Mutex _mu;
    private PodThumbJob[128] _queue;
    private size_t _head;
    private size_t _count;
    private Thread _thread;
    private shared bool _stop = false;
    private shared int _completedCount = 0;

    this() {
        _mu = new Mutex();
    }

    void start() {
        if (_thread !is null) return;
        atomicStore(_stop, false);
        _thread = new Thread(&runLoop);
        _thread.isDaemon = true;
        _thread.start();
    }

    void stop() {
        atomicStore(_stop, true);
        if (_thread !is null) {
            try {
                _thread.join(false);
            } catch (Exception) {
            }
            _thread = null;
        }
    }

    int completedTotal() const @safe @nogc nothrow {
        return atomicLoad(_completedCount);
    }

    void enqueue(string ffmpegBin, string videoPath, string cachePath) {
        if (!ffmpegBin.length || !videoPath.length || !cachePath.length) return;
        if (videoPath.length > 512 || cachePath.length > 512 || ffmpegBin.length > 512) return;

        _mu.lock();
        scope (exit) _mu.unlock();

        // Avoid duplicate queued jobs for the same cache path
        foreach (i; 0 .. _count) {
            size_t idx = (_head + i) % _queue.length;
            if (_queue[idx].cacheLen == cachePath.length
                && _queue[idx].cachePath[0 .. _queue[idx].cacheLen] == cachePath) {
                return;
            }
        }

        if (_count >= _queue.length) return;
        size_t tail = (_head + _count) % _queue.length;
        copyIntoFixed(ffmpegBin, _queue[tail].ffmpegBin[], _queue[tail].ffmpegLen);
        copyIntoFixed(videoPath, _queue[tail].videoPath[], _queue[tail].videoLen);
        copyIntoFixed(cachePath, _queue[tail].cachePath[], _queue[tail].cacheLen);
        _count++;
    }

    private bool pop(out PodThumbJob job) {
        _mu.lock();
        scope (exit) _mu.unlock();
        if (_count == 0) return false;
        job = _queue[_head];
        _head = (_head + 1) % _queue.length;
        _count--;
        return true;
    }

    private void runLoop() {
        while (!atomicLoad(_stop)) {
            PodThumbJob job;
            if (pop(job)) {
                string ff = job.ffmpegBin[0 .. job.ffmpegLen].idup;
                string vid = job.videoPath[0 .. job.videoLen].idup;
                string cache = job.cachePath[0 .. job.cacheLen].idup;
                if (generateThumbnailWithFfmpeg(ff, vid, cache)) {
                    atomicOp!"+="(_completedCount, 1);
                }
            } else {
                Thread.sleep(msecs(150));
            }
        }
    }
}

unittest {
    // Verify LeaguePoller cleanly reads from a live local HTTP server and shuts down cleanly
    import std.conv : to;
    import std.socket;

    auto listener = new TcpSocket();
    listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, true);
    listener.bind(new InternetAddress("127.0.0.1", 0));
    listener.listen(4);
    ushort port = (cast(InternetAddress) listener.localAddress).port;
    scope (exit) listener.close();

    string mockJson = `{"activePlayer":{"riotIdGameName":"WorkerTest"},"gameData":{"gameMode":"CLASSIC","gameTime":42.0}}`;
    auto serverThread = new Thread({
        try {
            auto clientSock = listener.accept();
            scope (exit) clientSock.close();
            ubyte[1024] reqBuf;
            clientSock.receive(reqBuf);
            string response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
                ~ mockJson.length.to!string ~ "\r\nConnection: close\r\n\r\n" ~ mockJson;
            clientSock.send(response);
        } catch (Exception) {
        }
    });
    serverThread.isDaemon = true;
    serverThread.start();

    auto poller = new LeaguePoller("http://127.0.0.1:" ~ port.to!string ~ "/liveclientdata/");
    poller.start();
    scope (exit) poller.stop();

    PollSnapshot snap;
    foreach (_; 0 .. 30) {
        snap = poller.readSnapshot();
        if (snap.sequence > 0) break;
        Thread.sleep(msecs(50));
    }
    assert(snap.sequence > 0);
    assert(snap.isRunning);
    assert(snap.gameMode == "CLASSIC");
    assert(snap.playerName == "WorkerTest");
}
