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
 * change. A phone or tablet gets 127.16-127.135, a computer 127.136-127.255: the
 * server allows runes on hotkeys for the first group only (data/lib/runes/rune_hand.lua).
 * The game server takes 10 connections from one address, and blocks one that
 * opens more than 10 in a row, so a family or a school with more players than that
 * spills over to a second address of its own, then a third. The bridge logs which is which. SAME_ADDRESS=1 turns that off. With
 * BRIDGE_IP=127.0.0.2 the bridge connects from that loopback address and starts
 * each connection with a PROXY protocol v1 line. The game server must have the
 * same address in config.lua: browserBridgeIp = "127.0.0.2".
 *
 * Settings (environment):
 *   LISTEN=127.0.0.1:8088  GAME_HOST=127.0.0.1  GAME_PORTS=7171,7172
 *   ORIGINS=https://backpackot.com   empty = any origin (tests only)
 *   MAX_PER_IP=40          BRIDGE_IP=127.0.0.2   empty = no PROXY line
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
const maxPerIp = Number(env.MAX_PER_IP || 40);
// Both below the limits of the game server (maxConnectionsPerIP and
// connectionRateLimitAllowed, 10 each): connections that just closed still count there.
const OPEN_PER_LOOPBACK = 8;
const ROW_PER_LOOPBACK = 8;
const ROW_GAP = 6000; // ms of quiet that end a row, 5000 in connection_rate_limiter.cpp
// What one real address may open: everybody in a class at once, but no flood.
const NEW_PER_PLACE = 100;
const NEW_WINDOW = 10000;
const HIGH_WATER = 1 << 20;

const places = new Map(); // real address: { open, fresh, since }
const loopbacks = new Map(); // address the game server sees: { open, row, last }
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

// The browser names the device itself. A page or an address cannot change that, only
// somebody who disguises the whole browser. An iPad names itself a Mac, so there the
// page adds ?touch.
function isPhone(request) {
  const agent = request.headers['user-agent'] || '';
  return /Android|iPhone|iPad|iPod/.test(agent) || (/Macintosh/.test(agent) && request.url.endsWith('?touch'));
}

// 127.16.0.0 - 127.255.255.255; the low ones are left for the machine itself. The
// first address with room is used, so a few players always get the same one.
function takeLoopback(place, phone) {
  const now = Date.now();
  for (let group = 0; ; group++) {
    const hash = crypto.createHash('sha256').update(group ? `${place} ${group}` : place).digest();
    const own = `127.${(phone ? 16 : 136) + (hash[0] % 120)}.${hash[1]}.${1 + (hash[2] % 254)}`;
    const seen = loopbacks.get(own) || { open: 0, row: 0, last: 0 };
    if (now - seen.last > ROW_GAP) seen.row = 0;
    if (seen.open >= OPEN_PER_LOOPBACK || seen.row >= ROW_PER_LOOPBACK) continue;
    seen.open++;
    seen.row++;
    seen.last = now;
    loopbacks.set(own, seen);
    return own;
  }
}

// What this real address has opened, connect() counts it up.
function placeFor(ip) {
  const place = net.isIPv6(ip) ? network64(ip) : ip; // an IPv6 player owns a whole /64
  const now = Date.now();
  if (!places.has(place)) places.set(place, { place, open: 0, fresh: 0, since: now });
  const seen = places.get(place);
  if (now - seen.since > NEW_WINDOW) Object.assign(seen, { fresh: 0, since: now });
  return seen;
}

setInterval(() => {
  const now = Date.now();
  for (const [own, seen] of loopbacks) if (!seen.open && now - seen.last > ROW_GAP) loopbacks.delete(own);
  for (const [place, seen] of places) if (!seen.open && now - seen.since > NEW_WINDOW) places.delete(place);
}, 60000).unref();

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
  const match = /\/ws\/(\d+)(?:\?touch)?$/.exec(request.url);
  const port = match && Number(match[1]);
  if (!ports.has(port)) return refuse(socket, '404 Not Found');
  if (origins.size && !origins.has(request.headers.origin)) return refuse(socket, '403 Forbidden');
  const ip = playerAddress(request);
  if (!net.isIP(ip)) return refuse(socket, '400 Bad Request');
  const place = placeFor(ip);
  if (place.open >= maxPerIp || place.fresh >= NEW_PER_PLACE) return refuse(socket, '429 Too Many Requests');
  wss.handleUpgrade(request, socket, head, (ws) => connect(ws, ip, port, place, isPhone(request)));
});

function connect(ws, ip, port, place, phone) {
  place.open++;
  place.fresh++;
  const own = env.BRIDGE_IP || (env.SAME_ADDRESS === '1' ? undefined : takeLoopback(place.place, phone));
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
    place.open--;
    if (loopbacks.has(own)) loopbacks.get(own).open--;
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
