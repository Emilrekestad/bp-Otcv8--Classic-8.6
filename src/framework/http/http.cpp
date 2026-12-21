#include <framework/global.h>
#include <framework/luaengine/luainterface.h>
#include <framework/util/crypt.h>
#include <framework/util/stats.h>
#include <framework/core/eventdispatcher.h>

#include "http.h"
#ifndef __EMSCRIPTEN__
#include "session.h"
#include "websocket.h"
#else
#include <emscripten.h>
#endif

Http g_http;

#ifdef __EMSCRIPTEN__
// The browser does the request (web/shell.html must be served from the site, or
// the site must allow the page's origin). kind: 0 get, 1 post, 2 download.
EM_JS(void, web_http_request, (int id, int kind, const char* url, const char* body, int bodySize, const char* headers, int timeout), {
    const options = { method: kind == 1 ? 'POST' : 'GET', headers: {} };
    UTF8ToString(headers).split('\n').forEach(function(line) {
        const at = line.indexOf(':');
        if (at > 0) options.headers[line.slice(0, at)] = line.slice(at + 1);
    });
    if (kind == 1) options.body = HEAPU8.slice(body, body + bodySize);
    const abort = new AbortController();
    options.signal = abort.signal;
    const timer = setTimeout(function() { abort.abort(); }, timeout * 1000);
    const requests = Module.httpRequests || (Module.httpRequests = {});
    requests[id] = abort;
    const done = function(bytes, status, error) {
        clearTimeout(timer);
        delete requests[id];
        const data = _malloc(bytes.length + 1);
        HEAPU8.set(bytes, data);
        const message = stringToNewUTF8(error);
        _web_http_done(id, status, data, bytes.length, message);
        _free(message);
        _free(data);
    };
    fetch(UTF8ToString(url), options).then(function(response) {
        return response.arrayBuffer().then(function(buffer) {
            done(new Uint8Array(buffer), response.status, response.ok ? '' : 'HTTP error ' + response.status);
        });
    }).catch(function(e) {
        done(new Uint8Array(0), 0, e.name == 'AbortError' ? 'Timeout' : 'Connection failed');
    });
});

EM_JS(void, web_http_cancel, (int id), {
    const request = Module.httpRequests && Module.httpRequests[id];
    if (request) request.abort();
});

struct WebRequest {
    int kind;
    std::string path;
    HttpResult_ptr result;
};
static std::map<int, WebRequest> g_webRequests;

static void startWebRequest(int id, int kind, const std::string& url, const std::string& body, const std::string& path, int timeout, const std::map<std::string, std::string>& headers)
{
    std::string headerLines;
    for (const auto& header : headers)
        headerLines += header.first + ":" + header.second + "\n";
    g_webRequests[id] = { kind, path, std::make_shared<HttpResult>(url, id) };
    web_http_request(id, kind, url.c_str(), body.data(), body.size(), headerLines.c_str(), timeout);
}

extern "C" EMSCRIPTEN_KEEPALIVE void web_http_done(int id, int status, const uint8_t* data, int size, const char* error)
{
    auto it = g_webRequests.find(id);
    if (it == g_webRequests.end())
        return;
    const WebRequest request = it->second;
    g_webRequests.erase(it);
    HttpResult_ptr result = request.result;
    result->status = status;
    result->body.assign(data, data + size);
    result->size = size;
    result->progress = 100;
    result->finished = true;
    result->error = error;
    g_dispatcher.addEventEx("Http::web", [request, result] {
        const std::string body(result->body.begin(), result->body.end());
        if (request.kind == 2)
            g_http.finishDownload(request.path, result, g_crypt.crc32(body, false));
        else
            g_lua.callGlobalField("g_http", request.kind == 1 ? "onPost" : "onGet", result->operationId, result->url, result->error, body);
    });
}

void Http::finishDownload(const std::string& path, const HttpResult_ptr& result, const std::string& checksum)
{
    if (result->error.empty())
        m_downloads[!path.empty() && path[0] == '/' ? path.substr(1) : path] = result;
    g_lua.callGlobalField("g_http", "onDownload", result->operationId, result->url, result->error, path, checksum, result);
}
#endif

void Http::init() {
    m_working = true;
#ifndef __EMSCRIPTEN__
    m_thread = std::thread([&] {
        m_ios.run();
    });
#endif
}

void Http::terminate() {
    if (!m_working)
        return;
    m_working = false;
#ifdef __EMSCRIPTEN__
    g_webRequests.clear();
    return;
#else
    for (auto& ws : m_websockets) {
        ws.second->close();
    }
#endif
    for (auto& op : m_operations) {
        op.second->canceled = true;
    }
    m_guard.reset();
    if (!m_thread.joinable()) {
        stdext::millisleep(100);
    }
    m_ios.stop();
    m_thread.join();
}

int Http::get(const std::string& url, int timeout, const std::map<std::string, std::string>& headers) {
    if (!timeout) // lua is not working with default values
        timeout = DefaultTimeout;
    int operationId = m_operationId++;

#ifdef __EMSCRIPTEN__
    startWebRequest(operationId, 0, url, "", "", timeout, headers);
    return operationId;
#endif
    boost::asio::post(m_ios, [&, url, timeout, operationId, headers] {
        auto request = std::make_shared<HttpRequest>(url, headers, timeout);
        auto result = std::make_shared<HttpResult>(url, operationId);
        m_operations[operationId] = result;
#ifndef __EMSCRIPTEN__
        auto session = std::make_shared<HttpSession>(m_ios, url, m_userAgent, request, result, [&](HttpResult_ptr result) {
            bool finished = result->finished;
            g_dispatcher.addEventEx("Http::onGet", [result, finished]() {
                if (!finished) {
                    g_lua.callGlobalField("g_http", "onGetProgress", result->operationId, result->url, result->progress);
                    return;
                }
                g_lua.callGlobalField("g_http", "onGet", result->operationId, result->url, result->error, std::string(result->body.begin(), result->body.end()));
            });
            if (finished) {
                m_operations.erase(operationId);
            }
        });
        session->start();
#endif
    });

    return operationId;
}

int Http::post(const std::string& url, const std::string& data, int timeout, const std::map<std::string, std::string>& headers) {
    if (!timeout) // lua is not working with default values
        timeout = DefaultTimeout;
    if (data.empty()) {
        g_logger.error(stdext::format("Invalid post request for %s, empty data, use get instead", url));
        return -1;
    }

    int operationId = m_operationId++;
#ifdef __EMSCRIPTEN__
    startWebRequest(operationId, 1, url, data, "", timeout, headers);
    return operationId;
#endif
    boost::asio::post(m_ios, [&, url, data, timeout, operationId, headers] {
        auto request = std::make_shared<HttpRequest>(url, headers, data, timeout);
        auto result = std::make_shared<HttpResult>(url, operationId);
        m_operations[operationId] = result;
#ifndef __EMSCRIPTEN__
        auto session = std::make_shared<HttpSession>(m_ios, url, m_userAgent, request, result, [&](HttpResult_ptr result) {
            bool finished = result->finished;
            g_dispatcher.addEventEx("Http::onPost", [result, finished]() {
                if (!finished) {
                    g_lua.callGlobalField("g_http", "onPostProgress", result->operationId, result->url, result->progress);
                    return;
                }
                g_lua.callGlobalField("g_http", "onPost", result->operationId, result->url, result->error, std::string(result->body.begin(), result->body.end()));
            });
            if (finished) {
                m_operations.erase(operationId);
            }
        });
        session->start();
#endif
    });
    return operationId;
}

int Http::download(const std::string& url, std::string path, int timeout, const std::map<std::string, std::string>& headers) {
    if (!timeout) // lua is not working with default values
        timeout = DefaultTimeout;

    int operationId = m_operationId++;
#ifdef __EMSCRIPTEN__
    startWebRequest(operationId, 2, url, "", path, timeout, headers);
    return operationId;
#endif
    boost::asio::post(m_ios, [&, url, path, timeout, operationId, headers] {
        auto request = std::make_shared<HttpRequest>(url, headers, timeout);
        auto result = std::make_shared<HttpResult>(url, operationId);
        m_operations[operationId] = result;
#ifndef __EMSCRIPTEN__
        auto session = std::make_shared<HttpSession>(m_ios, url, m_userAgent, request, result, [&, path](HttpResult_ptr result) {
            m_speed = ((result->size) * 10) / (1 + stdext::micros() - m_lastSpeedUpdate);
            m_lastSpeedUpdate = stdext::micros();

            if (!result->finished) {
                int speed = m_speed;
                g_dispatcher.addEventEx("Http::onDownloadProgress", [result, speed]() {
                    g_lua.callGlobalField("g_http", "onDownloadProgress", result->operationId, result->url, result->progress, speed);
                });
                return;
            }
            std::string checksum = g_crypt.crc32(std::string(result->body.begin(), result->body.end()), false);
            g_dispatcher.addEventEx("Http::onDownload", [&, result, path, checksum]() {
                if (result->error.empty()) {
                    if (!path.empty() && path[0] == '/')
                        m_downloads[path.substr(1)] = result;
                    else
                        m_downloads[path] = result;
                }
                g_lua.callGlobalField("g_http", "onDownload", result->operationId, result->url, result->error, path, checksum, result);
            });
            m_operations.erase(operationId);
        });
        session->start();
#endif
    });
    return operationId;
}

int Http::ws(const std::string& url, int timeout)
{
    if (!timeout) // lua is not working with default values
        timeout = DefaultTimeout;
    int operationId = m_operationId++;

    boost::asio::post(m_ios, [&, url, timeout, operationId] {
        auto result = std::make_shared<HttpResult>();
        result->url = url;
        result->operationId = operationId;
        m_operations[operationId] = result;
#ifndef __EMSCRIPTEN__
        auto session = std::make_shared<WebsocketSession>(m_ios, url, m_userAgent, timeout, result, [&, result](WebsocketCallbackType type, std::string message) {
            g_dispatcher.addEventEx("Http::ws", [result, type, message]() {
                if (type == WEBSOCKET_OPEN) {
                    g_lua.callGlobalField("g_http", "onWsOpen", result->operationId, message);
                } else if (type == WEBSOCKET_MESSAGE) {
                    g_lua.callGlobalField("g_http", "onWsMessage", result->operationId, message);
                } else if (type == WEBSOCKET_CLOSE) {
                    g_lua.callGlobalField("g_http", "onWsClose", result->operationId, message);
                } else if (type == WEBSOCKET_ERROR) {
                    g_lua.callGlobalField("g_http", "onWsError", result->operationId, message);
                }
            });
            if (type == WEBSOCKET_CLOSE) {
                m_websockets.erase(result->operationId);
            }
        });
        m_websockets[result->operationId] = session;
        session->start();
#endif
    });

    return operationId;
}

bool Http::wsSend(int operationId, std::string message)
{
#ifndef __EMSCRIPTEN__
    boost::asio::post(m_ios, [&, operationId, message] {
        auto wit = m_websockets.find(operationId);
        if (wit == m_websockets.end()) {
            return;
        }
        wit->second->send(message);
    });
#endif
    return true;
}

bool Http::wsClose(int operationId)
{
    cancel(operationId);
    return true;
}


bool Http::cancel(int id) {
#ifndef __EMSCRIPTEN__
    boost::asio::post(m_ios, [&, id] {
        auto wit = m_websockets.find(id);
        if (wit != m_websockets.end()) {
            wit->second->close();
        }
        auto it = m_operations.find(id);
        if (it == m_operations.end())
            return;
        if (it->second->canceled)
            return;
        it->second->canceled = true;
        if (auto session = it->second->session.lock()) {
            session->cancel();
        }
    });
#else
    g_webRequests.erase(id);
    web_http_cancel(id);
#endif
    return true;
}

