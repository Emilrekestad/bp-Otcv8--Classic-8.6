#!/usr/bin/env node
'use strict';
/*
 * WebSocket to TCP bridge for the browser client.
 *
 * A page can only open WebSockets, the game server only speaks TCP. For every
 * WebSocket at /play/ws/<port> this opens a TCP connection to the game server
 * and passes the bytes both ways unchanged (they stay RSA/XTEA encrypted).
 *
 * The server must see the player's own address (bans, connection limits). With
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
const http = require('http');
const net = require('net');
const { WebSocketServer } = require('ws');

const env = process.env;
const [listenHost, listenPort] = (env.LISTEN || '127.0.0.1:8088').split(':');
const gameHost = env.GAME_HOST || '127.0.0.1';
const ports = new Set((env.GAME_PORTS || '7171,7172').split(',').map(Number));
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
  const game = net.connect({
    host: gameHost,
    port,
    noDelay: true,
    localAddress: env.BRIDGE_IP || undefined,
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
