module league_sdk;

import std.conv : to;
import std.json : JSONType, JSONValue, parseJSON;
import std.string : indexOf, startsWith;

/**
 * Parsed HTTP/HTTPS URL components.
 */
struct ParsedUrl {
    bool valid;
    bool secure;
    string host;
    ushort port;
    string path;
}

/**
 * Parses an http:// or https:// URL into host, port, and path.
 */
ParsedUrl parseHttpUrl(string url) {
    ParsedUrl result;

    string rest;
    if (url.startsWith("https://")) {
        result.secure = true;
        result.port = 443;
        rest = url[8 .. $];
    } else if (url.startsWith("http://")) {
        result.secure = false;
        result.port = 80;
        rest = url[7 .. $];
    } else {
        return result;
    }

    if (rest.length == 0) {
        return result;
    }

    ptrdiff_t slashIdx = rest.indexOf('/');
    string authority;
    if (slashIdx >= 0) {
        authority = rest[0 .. slashIdx];
        result.path = rest[slashIdx .. $];
    } else {
        authority = rest;
        result.path = "/";
    }

    if (authority.length == 0) {
        return result;
    }

    ptrdiff_t colonIdx = authority.indexOf(':');
    if (colonIdx >= 0) {
        result.host = authority[0 .. colonIdx];
        string portStr = authority[colonIdx + 1 .. $];
        if (result.host.length == 0 || portStr.length == 0) {
            return result;
        }
        try {
            result.port = portStr.to!ushort;
        } catch (Exception) {
            return result;
        }
    } else {
        result.host = authority;
    }

    result.valid = result.host.length > 0 && result.port > 0;
    return result;
}

/**
 * Summary of an active League of Legends match from the Live Client Data API.
 */
struct GameInfo {
    bool isRunning;
    string activePlayerName;
    string gameMode;
    double gameTimeSeconds = 0.0;
}

/**
 * Extracts GameInfo from a parsed Live Client Data API JSON payload.
 */
GameInfo parseGameInfo(JSONValue data) {
    GameInfo info;
    if (data.type != JSONType.object) {
        return info;
    }

    info.isRunning = true;

    if (auto activePlayer = "activePlayer" in data) {
        if (activePlayer.type == JSONType.object) {
            if (auto name = "riotIdGameName" in *activePlayer) {
                if (name.type == JSONType.string) {
                    info.activePlayerName = name.str;
                }
            }
            if (info.activePlayerName.length == 0) {
                if (auto name = "summonerName" in *activePlayer) {
                    if (name.type == JSONType.string) {
                        info.activePlayerName = name.str;
                    }
                }
            }
        }
    }

    if (auto gameData = "gameData" in data) {
        if (gameData.type == JSONType.object) {
            if (auto mode = "gameMode" in *gameData) {
                if (mode.type == JSONType.string) {
                    info.gameMode = mode.str;
                }
            }
            if (auto gameTime = "gameTime" in *gameData) {
                if (gameTime.type == JSONType.float_) {
                    info.gameTimeSeconds = gameTime.floating;
                } else if (gameTime.type == JSONType.integer) {
                    info.gameTimeSeconds = cast(double) gameTime.integer;
                }
            }
        }
    }

    return info;
}

struct HttpResponse {
    int statusCode;
    string body;
    bool ok;
}

version (Windows) {
    import core.sys.windows.windows;
    import std.utf : toUTF16z;

    private alias HINTERNET = void*;
    private alias INTERNET_PORT = ushort;

    private enum DWORD WINHTTP_ACCESS_TYPE_NO_PROXY = 1;
    private enum DWORD WINHTTP_FLAG_SECURE = 0x00800000;
    private enum DWORD WINHTTP_OPTION_SECURITY_FLAGS = 31;
    private enum DWORD SECURITY_FLAG_IGNORE_UNKNOWN_CA = 0x00000100;
    private enum DWORD SECURITY_FLAG_IGNORE_CERT_DATE_INVALID = 0x00002000;
    private enum DWORD SECURITY_FLAG_IGNORE_CERT_CN_INVALID = 0x00001000;
    private enum DWORD SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE = 0x00000200;
    private enum DWORD WINHTTP_QUERY_STATUS_CODE = 19;
    private enum DWORD WINHTTP_QUERY_FLAG_NUMBER = 0x20000000;

    private extern (Windows) nothrow @nogc {
        HINTERNET WinHttpOpen(LPCWSTR pszAgentW, DWORD dwAccessType, LPCWSTR pszProxyW, LPCWSTR pszProxyBypassW, DWORD dwFlags);
        BOOL WinHttpSetTimeouts(HINTERNET hInternet, int nResolveTimeout, int nConnectTimeout, int nSendTimeout, int nReceiveTimeout);
        HINTERNET WinHttpConnect(HINTERNET hSession, LPCWSTR pswzServerName, INTERNET_PORT nServerPort, DWORD dwReserved);
        HINTERNET WinHttpOpenRequest(HINTERNET hConnect, LPCWSTR pwszVerb, LPCWSTR pwszObjectName, LPCWSTR pwszVersion, LPCWSTR pwszReferrer, LPCWSTR* ppwszAcceptTypes, DWORD dwFlags);
        BOOL WinHttpSetOption(HINTERNET hInternet, DWORD dwOption, LPVOID lpBuffer, DWORD dwBufferLength);
        BOOL WinHttpSendRequest(HINTERNET hRequest, LPCWSTR lpszHeaders, DWORD dwHeadersLength, LPVOID lpOptional, DWORD dwOptionalLength, DWORD dwTotalLength, size_t dwContext);
        BOOL WinHttpReceiveResponse(HINTERNET hRequest, LPVOID lpReserved);
        BOOL WinHttpQueryHeaders(HINTERNET hRequest, DWORD dwInfoLevel, LPCWSTR pwszName, LPVOID lpBuffer, LPDWORD lpdwBufferLength, LPDWORD lpdwIndex);
        BOOL WinHttpQueryDataAvailable(HINTERNET hRequest, LPDWORD lpdwNumberOfBytesAvailable);
        BOOL WinHttpReadData(HINTERNET hRequest, LPVOID lpBuffer, DWORD dwNumberOfBytesToRead, LPDWORD lpdwNumberOfBytesRead);
        BOOL WinHttpCloseHandle(HINTERNET hInternet);
    }

    /**
     * Performs an HTTP or HTTPS GET request using Windows native WinHTTP.
     * Does not require OpenSSL DLLs and supports self-signed certificates when verifyPeer is false.
     */
    HttpResponse httpGet(string url, bool verifyPeer, int timeoutMs = 2000) {
        HttpResponse resp;
        auto parsed = parseHttpUrl(url);
        if (!parsed.valid) {
            return resp;
        }

        HINTERNET hSession = WinHttpOpen(
            "LeagueRecorder/0.1"w.ptr,
            WINHTTP_ACCESS_TYPE_NO_PROXY,
            null,
            null,
            0
        );
        if (hSession is null) {
            return resp;
        }
        scope (exit) WinHttpCloseHandle(hSession);

        WinHttpSetTimeouts(hSession, timeoutMs, timeoutMs, timeoutMs, timeoutMs);

        HINTERNET hConnect = WinHttpConnect(
            hSession,
            toUTF16z(parsed.host),
            parsed.port,
            0
        );
        if (hConnect is null) {
            return resp;
        }
        scope (exit) WinHttpCloseHandle(hConnect);

        DWORD flags = parsed.secure ? WINHTTP_FLAG_SECURE : 0;
        HINTERNET hRequest = WinHttpOpenRequest(
            hConnect,
            "GET"w.ptr,
            toUTF16z(parsed.path),
            null,
            null,
            null,
            flags
        );
        if (hRequest is null) {
            return resp;
        }
        scope (exit) WinHttpCloseHandle(hRequest);

        if (parsed.secure && !verifyPeer) {
            DWORD secFlags = SECURITY_FLAG_IGNORE_UNKNOWN_CA
                | SECURITY_FLAG_IGNORE_CERT_DATE_INVALID
                | SECURITY_FLAG_IGNORE_CERT_CN_INVALID
                | SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE;
            WinHttpSetOption(hRequest, WINHTTP_OPTION_SECURITY_FLAGS, &secFlags, DWORD.sizeof);
        }

        if (!WinHttpSendRequest(hRequest, null, 0, null, 0, 0, 0)) {
            return resp;
        }

        if (!WinHttpReceiveResponse(hRequest, null)) {
            return resp;
        }

        DWORD statusCode = 0;
        DWORD statusSize = DWORD.sizeof;
        if (!WinHttpQueryHeaders(
                hRequest,
                WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                null,
                &statusCode,
                &statusSize,
                null)) {
            return resp;
        }

        char[] bodyBuf;
        while (true) {
            DWORD avail = 0;
            if (!WinHttpQueryDataAvailable(hRequest, &avail) || avail == 0) {
                break;
            }
            size_t oldLen = bodyBuf.length;
            bodyBuf.length = oldLen + avail;
            DWORD bytesRead = 0;
            if (!WinHttpReadData(hRequest, bodyBuf.ptr + oldLen, avail, &bytesRead)) {
                bodyBuf.length = oldLen;
                break;
            }
            bodyBuf.length = oldLen + bytesRead;
            if (bytesRead == 0) {
                break;
            }
        }

        resp.statusCode = cast(int) statusCode;
        resp.body = cast(string) bodyBuf.idup;
        resp.ok = true;
        return resp;
    }
} else {
    import core.time : msecs;
    import requests;

    HttpResponse httpGet(string url, bool verifyPeer, int timeoutMs = 2000) {
        HttpResponse resp;
        try {
            auto rq = Request();
            rq.sslSetVerifyPeer = verifyPeer;
            rq.timeout = msecs(timeoutMs);
            auto rs = rq.get(url);
            resp.statusCode = rs.code;
            resp.body = cast(string) rs.responseBody.data.idup;
            resp.ok = true;
        } catch (Exception) {
            // Connection failed or timed out
        }
        return resp;
    }
}

/**
 * Interface to League of Legends Live Client Data API.
 */
class LeagueClient {
    private string _baseUrl;
    private int _timeoutMs;

    this(string baseUrl = "https://127.0.0.1:2999/liveclientdata/", int timeoutMs = 2000) {
        _baseUrl = baseUrl;
        _timeoutMs = timeoutMs;
    }

    @property string baseUrl() const { return _baseUrl; }

    /**
     * Fetches all game data from the local League client.
     */
    JSONValue getAllGameData() {
        try {
            // League Live Client Data API uses a local self-signed certificate on 127.0.0.1:2999
            auto rs = httpGet(_baseUrl ~ "allgamedata", false, _timeoutMs);
            if (rs.ok && rs.statusCode == 200 && rs.body.length > 0) {
                return parseJSON(rs.body);
            }
        } catch (Exception) {
            // Game likely not running or invalid JSON payload
        }
        return JSONValue(null);
    }

    /**
     * Returns structured game information if a match is currently active.
     */
    GameInfo getGameInfo() {
        auto data = getAllGameData();
        return parseGameInfo(data);
    }

    /**
     * Checks if a game is currently in progress.
     */
    bool isGameRunning() {
        auto data = getAllGameData();
        return data.type == JSONType.object;
    }
}

unittest {
    // URL parser tests
    auto httpsUrl = parseHttpUrl("https://127.0.0.1:2999/liveclientdata/allgamedata");
    assert(httpsUrl.valid);
    assert(httpsUrl.secure);
    assert(httpsUrl.host == "127.0.0.1");
    assert(httpsUrl.port == 2999);
    assert(httpsUrl.path == "/liveclientdata/allgamedata");

    auto httpDefaultPort = parseHttpUrl("http://localhost/test");
    assert(httpDefaultPort.valid);
    assert(!httpDefaultPort.secure);
    assert(httpDefaultPort.host == "localhost");
    assert(httpDefaultPort.port == 80);
    assert(httpDefaultPort.path == "/test");

    assert(!parseHttpUrl("ftp://127.0.0.1/file").valid);
    assert(!parseHttpUrl("https://").valid);
    assert(!parseHttpUrl("http://127.0.0.1:notaport/x").valid);

    // GameInfo JSON parsing tests
    auto payload = parseJSON(`{
        "activePlayer": {"riotIdGameName": "Faker", "summonerName": "HideOnBush"},
        "gameData": {"gameMode": "CLASSIC", "gameTime": 245.5}
    }`);
    auto info = parseGameInfo(payload);
    assert(info.isRunning);
    assert(info.activePlayerName == "Faker");
    assert(info.gameMode == "CLASSIC");
    assert(info.gameTimeSeconds > 245.0 && info.gameTimeSeconds < 246.0);

    auto emptyInfo = parseGameInfo(JSONValue(null));
    assert(!emptyInfo.isRunning);
}

unittest {
    // Live local HTTP server integration test for LeagueClient
    import core.thread : Thread;
    import std.socket;

    auto listener = new TcpSocket();
    listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, true);
    listener.bind(new InternetAddress("127.0.0.1", 0));
    listener.listen(2);
    auto localAddr = cast(InternetAddress) listener.localAddress;
    ushort port = localAddr.port;
    scope (exit) listener.close();

    string mockJson = `{"activePlayer":{"riotIdGameName":"TestPlayer"},"gameData":{"gameMode":"ARAM","gameTime":120.0}}`;
    auto serverThread = new Thread({
        auto clientSock = listener.accept();
        scope (exit) clientSock.close();
        ubyte[1024] reqBuf;
        clientSock.receive(reqBuf);
        string response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
            ~ mockJson.length.to!string ~ "\r\nConnection: close\r\n\r\n" ~ mockJson;
        clientSock.send(response);
    });
    serverThread.start();

    auto client = new LeagueClient("http://127.0.0.1:" ~ port.to!string ~ "/liveclientdata/", 2000);
    auto info = client.getGameInfo();
    serverThread.join();

    assert(info.isRunning);
    assert(info.activePlayerName == "TestPlayer");
    assert(info.gameMode == "ARAM");
    assert(info.gameTimeSeconds == 120.0);
}
