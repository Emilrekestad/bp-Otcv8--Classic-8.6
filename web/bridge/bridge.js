#!/usr/bin/env node
'use strict';
/*
 * WebSocket to TCP bridge for the browser client.
 *
 * A page can only open WebSockets, the game server only speaks TCP. For every
 * WebSocket at /play/ws/<port> this opens a TCP connection to the game server
 * and passes the bytes both ways unchanged (they stay RSA/XTEA encrypted).
 *
 * The server must tell players apart (bans, connection limits). Without BRIDGE_IP
 * every player gets a loopback address of their own, 127.x.y.z, made from the real
 * one: the same player always has the same address, and the game server needs no
 * change. The bridge logs which is which. SAME_ADDRESS=1 turns that off. With
 * BRIDGE_IP=127.0.0.2 the bridge connects from that loopback address and starts
 * each connection with a PROXY protocol v1 line. The game server must have the
 * same address in config.lua: browserBridgeIp = "127.0.0.2".
 *
 * Settings (environment):
 *   LISTEN=127.0.0.1:8088  GAME_HOST=127.0.0.1  GAME_PORTS=7171,7172
 *   ORIGINS=https://backpackot.com   empty = any origin (tests only)
 *   MAX_PER_IP=10          BRIDGE_IP=127.0.0.2   empty = no PROXY line
 *   TRUST_FORWARDED=1      take the address from X-Real-IP (set by nginx)
 */
const crypto = require('crypto');
const http = require('http');
const net = require('net');
const { WebSocketServer } = require('ws');

const env = process.env;
const [listenHost, listenPort] = (env.LISTEN || '127.0.0.1:8088').split(':');
const gameHost = env.GAME_HOST || '127.0.0.1';
const ports = new Set((env.GAME_PORTS || '7171,7172').split(',').map(Number));
const [loginPort] = ports;
const origins = new Set((env.ORIGINS || '').split(',').filter(Boolean));
const maxPerIp = Number(env.MAX_PER_IP || 10);
const HIGH_WATER = 1 << 20;

const perIp = new Map();
const wss = new WebSocketServer({
  noServer: true,
  maxPayload: 64 * 1024, // the largest client packet is far below this
  perMessageDeflate: false, // the game stream is encrypted, it does not shrink
  handleProtocols: (protocols) => (protocols.has('binary') ? 'binary' : false),
});

function playerAddress(request) {
  const forwarded = env.TRUST_FORWARDED === '1' && request.headers['x-real-ip'];
  const address = forwarded || request.socket.remoteAddress || '';
  return address.replace(/^::ffff:/, '');
}

// 127.16.0.0 - 127.255.255.255; the low ones are left for the machine itself. An
// IPv6 player owns a whole /64, so only that half counts.
function loopbackFor(ip) {
  const hash = crypto.createHash('sha256').update(net.isIPv6(ip) ? network64(ip) : ip).digest();
  return `127.${16 + (hash[0] % 240)}.${hash[1]}.${1 + (hash[2] % 254)}`;
}

function network64(ip) {
  const [head, tail = ''] = ip.split('::');
  const start = head.split(':').filter(Boolean);
  const end = tail.split(':').filter(Boolean);
  const all = ip.includes('::') ? [...start, ...Array(Math.max(0, 8 - start.length - end.length)).fill('0'), ...end] : start;
  return all.slice(0, 4).map((part) => parseInt(part, 16).toString(16)).join(':');
}

function refuse(socket, status) {
  socket.end(`HTTP/1.1 ${status}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
}

const server = http.createServer((request, response) => {
  response.writeHead(request.url === '/health' ? 200 : 404).end();
});

server.on('upgrade', (request, socket, head) => {
  socket.on('error', () => {});
  const match = /\/ws\/(\d+)$/.exec(request.url);
  const port = match && Number(match[1]);
  if (!ports.has(port)) return refuse(socket, '404 Not Found');
  if (origins.size && !origins.has(request.headers.origin)) return refuse(socket, '403 Forbidden');
  const ip = playerAddress(request);
  if (!net.isIP(ip)) return refuse(socket, '400 Bad Request');
  if ((perIp.get(ip) || 0) >= maxPerIp) return refuse(socket, '429 Too Many Requests');
  wss.handleUpgrade(request, socket, head, (ws) => connect(ws, ip, port));
});

function connect(ws, ip, port) {
  perIp.set(ip, (perIp.get(ip) || 0) + 1);
  const own = env.BRIDGE_IP || (env.SAME_ADDRESS === '1' ? undefined : loopbackFor(ip));
  if (port !== loginPort) console.log(`${ip} plays as ${own}`);
  const game = net.connect({
    host: gameHost,
    port,
    noDelay: true,
    localAddress: own,
  });

  if (env.BRIDGE_IP) {
    const family = net.isIPv6(ip) ? 'TCP6' : 'TCP4';
    const to = family === 'TCP6' ? '::1' : '127.0.0.1';
    game.write(`PROXY ${family} ${ip} ${to} 1 ${port}\r\n`);
  }

  // A connection that only opens and says nothing is not a player.
  let heard = false;
  const silent = setTimeout(() => { if (!heard) ws.terminate(); }, 30000);

  ws.on('message', (data) => {
    heard = true;
    if (!game.write(data)) ws.pause();
  });
  game.on('drain', () => ws.resume());
  game.on('data', (data) => {
    ws.send(data, { binary: true }, () => {
      if (game.isPaused() && ws.bufferedAmount < HIGH_WATER / 2) game.resume();
    });
    if (ws.bufferedAmount > HIGH_WATER) game.pause();
  });

  let closed = false;
  const close = () => {
    if (closed) return;
    closed = true;
    clearTimeout(silent);
    const left = perIp.get(ip) - 1;
    if (left > 0) perIp.set(ip, left);
    else perIp.delete(ip);
    game.end();
    ws.close();
  };
  ws.on('close', close);
  ws.on('error', close);
  game.on('close', close);
  game.on('error', close);
}

server.listen(Number(listenPort), listenHost, () => {
  console.log(`bridge on ${listenHost}:${listenPort} -> ${gameHost}:${[...ports].join(',')}`);
});
