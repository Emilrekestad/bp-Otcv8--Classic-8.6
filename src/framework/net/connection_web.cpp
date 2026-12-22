/*
 * Copyright (c) 2010-2017 OTClient <https://github.com/edubart/otclient>
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
// The browser build's Connection. A page cannot open a TCP socket, so the game
// stream travels inside a WebSocket to web/bridge, which passes the bytes on to
// the login or game port unchanged. Module.gameSocketUrl(port) gives the address.

#ifdef __EMSCRIPTEN__

#include "connection.h"

#include <framework/core/application.h>
#include <framework/core/eventdispatcher.h>
#include <framework/util/stats.h>
#include <boost/asio.hpp>
#include <emscripten.h>

asio::io_service g_ioService;
std::map<int, Connection*> Connection::m_sockets;

EM_JS(int, web_socket_open, (int port), {
    const sockets = Module.gameSockets || (Module.gameSockets = { next: 1, list: {} });
    const id = sockets.next++;
    const entry = sockets.list[id] = { state: 0, queue: [], ws: null };
    // the game needs all its files; the login screen came up without most of them
    const open = function() { try {
        if (sockets.list[id] !== entry) return;
        const ws = entry.ws = new WebSocket(Module.gameSocketUrl(port), 'binary');
        ws.binaryType = 'arraybuffer';
        ws.onopen = function() { entry.state = 1; };
        ws.onmessage = function(e) {
            entry.queue.push(new Uint8Array(e.data));
            // a hidden tab gets no animation frames: keep the game answering pings
            if (document.hidden && Module.pollHidden) Module.pollHidden();
        };
        ws.onclose = function() { entry.state = entry.state == 0 ? 3 : 2; };
    } catch (e) {
        entry.state = 3;
    } };
    if (Module.allFiles) Module.allFiles.then(open, function() { entry.state = 3; });
    else open();
    return id;
});

// 0 connecting, 1 open, 2 closed by the other side, 3 could not connect
EM_JS(int, web_socket_state, (int id), {
    const entry = Module.gameSockets.list[id];
    return entry ? entry.state : 2;
});

EM_JS(int, web_socket_pending, (int id), {
    const entry = Module.gameSockets.list[id];
    return entry && entry.queue.length ? entry.queue[0].length : 0;
});

EM_JS(void, web_socket_take, (int id, char* to), {
    HEAPU8.set(Module.gameSockets.list[id].queue.shift(), to);
});

EM_JS(void, web_socket_send, (int id, const char* data, int size), {
    const entry = Module.gameSockets.list[id];
    if (entry && entry.state == 1) entry.ws.send(HEAPU8.slice(data, data + size));
});

EM_JS(void, web_socket_close, (int id), {
    const entry = Module.gameSockets.list[id];
    if (!entry) return;
    delete Module.gameSockets.list[id];
    if (entry.ws) {
        entry.ws.onmessage = entry.ws.onclose = null;
        entry.ws.close();
    }
});

Connection::Connection()
{
    m_connected = false;
    m_connecting = false;
}

Connection::~Connection()
{
    VALIDATE(!g_app.isTerminated());
    close();
}

void Connection::poll()
{
    AutoStat s(STATS_MAIN, "PollConnection");
    g_ioService.reset();
    g_ioService.poll();

    std::vector<ConnectionPtr> connections;
    for (const auto& it : m_sockets)
        connections.push_back(it.second->asConnection());

    for (const ConnectionPtr& connection : connections) {
        const int id = connection->m_socketId;
        if (!id)
            continue;

        while (const int size = web_socket_pending(id)) {
            const size_t offset = connection->m_received.size();
            connection->m_received.resize(offset + size);
            web_socket_take(id, &connection->m_received[offset]);
            connection->m_activityTimer.restart();
        }

        const int state = web_socket_state(id);
        if (connection->m_connecting && state == 1) {
            connection->m_connecting = false;
            connection->m_connected = true;
            connection->m_activityTimer.restart();
            if (connection->m_connectCallback)
                connection->m_connectCallback();
        }

        connection->deliver();

        if (connection->m_socketId != id)
            continue; // closed by a callback
        if (!connection->m_pendingWrite.empty()) {
            web_socket_send(id, connection->m_pendingWrite.data(), connection->m_pendingWrite.size());
            connection->m_pendingWrite.clear();
        }

        if (state == 3)
            connection->fail(asio::error::connection_refused);
        else if (state == 2)
            connection->fail(asio::error::eof);
        else if ((connection->m_connecting || connection->m_readMode != ReadMode::None) &&
                 stdext::millis() - connection->m_readStart > READ_TIMEOUT * 1000)
            connection->fail(asio::error::timed_out);
    }
}

void Connection::terminate()
{
    g_ioService.stop();
}

void Connection::close()
{
    if (m_socketId) {
        if (m_connected && !m_error && !m_pendingWrite.empty())
            web_socket_send(m_socketId, m_pendingWrite.data(), m_pendingWrite.size());
        web_socket_close(m_socketId);
        m_sockets.erase(m_socketId);
        m_socketId = 0;
    }
    m_pendingWrite.clear();
    m_received.clear();
    m_readMode = ReadMode::None;
    m_connecting = false;
    m_connected = false;
    m_connectCallback = nullptr;
    m_errorCallback = nullptr;
    m_recvCallback = nullptr;
}

void Connection::connect(const std::string& host, uint16 port, const std::function<void()>& connectCallback)
{
    m_connected = false;
    m_connecting = true;
    m_error.clear();
    m_connectCallback = connectCallback;
    m_readStart = stdext::millis();
    m_socketId = web_socket_open(port); // the bridge knows the host
    m_sockets[m_socketId] = this;
}

void Connection::write(uint8* buffer, size_t size)
{
    if (m_connected)
        m_pendingWrite.append((const char*)buffer, size);
}

void Connection::read(uint32 bytes, const RecvCallback& callback)
{
    if (!m_connected)
        return;
    m_recvCallback = callback;
    m_readMode = ReadMode::Exact;
    m_readBytes = bytes;
    m_readStart = stdext::millis();
}

void Connection::read_until(const std::string& what, const RecvCallback& callback)
{
    if (!m_connected)
        return;
    m_recvCallback = callback;
    m_readMode = ReadMode::Until;
    m_readUntil = what;
    m_readStart = stdext::millis();
}

void Connection::read_some(const RecvCallback& callback)
{
    if (!m_connected)
        return;
    m_recvCallback = callback;
    m_readMode = ReadMode::Some;
    m_readStart = stdext::millis();
}

// Hands over every read that the received bytes can complete. A callback
// usually asks for the next read, and may also close the connection.
void Connection::deliver()
{
    const ConnectionPtr self = asConnection();
    size_t offset = 0;
    std::string received;
    received.swap(m_received);

    while (m_connected && m_readMode != ReadMode::None) {
        const size_t available = received.size() - offset;
        size_t size = 0;
        if (m_readMode == ReadMode::Exact) {
            if (available < m_readBytes)
                break;
            size = m_readBytes;
        } else if (m_readMode == ReadMode::Until) {
            const size_t found = received.find(m_readUntil, offset);
            if (found == std::string::npos)
                break;
            size = found + m_readUntil.size() - offset;
        } else {
            if (available == 0)
                break;
            size = std::min<size_t>(available, RECV_BUFFER_SIZE);
        }

        m_readMode = ReadMode::None;
        const RecvCallback callback = m_recvCallback;
        uint8* data = (uint8*)&received[offset];
        offset += size;
        if (callback)
            callback(data, size);
    }

    if (m_connected)
        m_received = received.substr(offset);
}

void Connection::fail(const boost::system::error_code& error)
{
    const ConnectionPtr self = asConnection();
    m_error = error;
    if (m_errorCallback)
        m_errorCallback(error);
    close();
}

int Connection::getIp()
{
    return 0;
}

#endif
