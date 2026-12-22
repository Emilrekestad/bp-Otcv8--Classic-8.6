# BackpackOT in the browser

The same client as on Windows, compiled to WebAssembly. It runs in Chrome 95+,
Firefox 100+ and Safari 15.2+, on Windows, Mac, Linux, Android and iPhone.

    browser page  --WebSocket-->  nginx  -->  bridge/bridge.js  --TCP-->  game server

## Parts

| File | What it does |
|---|---|
| `CMakeLists.txt`, `build.sh`, `sources.txt` | the build |
| `shell.html` | the page: loads the files, passes mouse, keys and touch to the client |
| `tools/split_spr.py` | cuts `Tibia.spr` into small files, downloaded only when needed |
| `tools/package_data.py` | packs `init.lua`, `data/` and `modules/` into `data.zip` (needed before the login) and `rest.zip` (fetched meanwhile) |
| `tools/first_files.js` | makes the list of files that `data.zip` needs |
| `bridge/` | WebSocket to TCP bridge (Node), runs next to the game server |
| `lua-5.1.5-luajit-syntax.patch` | LuaJIT cannot run in a browser; this teaches Lua 5.1 the LuaJIT syntax our scripts use |

In the C++ code everything for the browser is behind `__EMSCRIPTEN__`:
`webwindow`, `webplatform`, `connection_web`, and small guards elsewhere.

## Build

    web/build.sh <client folder> <things folder> <out folder>

The client folder must hold plain `.lua` files. The release tree does not work:
its scripts are LuaJIT bytecode.

Test it: `cd web/bridge && npm ci && node bridge.js`, serve the out folder at
`/play/`, and pass `/play/ws/` on to the bridge. `?mobile=1` or `?mobile=0`
forces touch mode on or off.

## On a server

1. `config.lua`: `browserBridgeIp = "127.0.0.2"`. The server then reads each
   player's own IP address from the bridge, so bans and limits work.
2. Run the bridge as its own user, with
   `BRIDGE_IP=127.0.0.2 TRUST_FORWARDED=1 ORIGINS=https://backpackot.com`.
3. nginx:

```nginx
location ^~ /play/ {
    alias /var/www/backpackot/play/;
    types { text/html html; text/javascript js; application/wasm wasm; application/zip zip; }
    default_type application/octet-stream;
    gzip_static on;
    add_header Cache-Control "no-cache";
}
location ^~ /play/sprites/ {
    alias /var/www/backpackot/play/sprites/;
    gzip_static always;
    gunzip on;
    default_type application/octet-stream;
    add_header Cache-Control "public, max-age=604800";
}
location ^~ /play/ws/ {
    proxy_pass http://127.0.0.1:8088;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Real-IP $remote_addr;
    proxy_read_timeout 1h;
}
```

## Not done yet

- Sound (`-DWEB_SOUND=ON` needs ogg and vorbis).
- Phones and tablets have their own screen (`modules/client_mobile`), tried only in
  simulated sizes. A tablet still gets the phone layout, with more of the map.
- Tests on a real iPhone, iPad, Android phone and Mac.
