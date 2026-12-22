#!/bin/bash
# Builds the browser client into <out>:
#
#   web/build.sh <client folder> <things folder> <out folder>
#
# <client folder>  init.lua, data/ and modules/ as plain source files (the dev
#                  tree, NOT the release tree: LuaJIT bytecode cannot run here)
# <things folder>  the folder that holds 860/Tibia.dat, .spr and .otfi
#
# Needs: emcc (Emscripten 4.0 or newer), cmake, ninja, curl, patch, python3
# with Pillow.
set -euo pipefail

web=$(cd "$(dirname "$0")" && pwd)
client=$(cd "$1" && pwd)
things=$(cd "$2" && pwd)
mkdir -p "$3"
out=$(cd "$3" && pwd)
work=${WORK_DIR:-$web/.build}
mkdir -p "$work/src"

# name, address, sha256
fetch() {
  local file="$work/src/$1"
  [ -f "$file" ] || curl -fsSL "$2" -o "$file"
  echo "$3  $file" | sha256sum -c --quiet
  tar -xf "$file" -C "$work/src"
}

if [ ! -f "$work/src/ready" ]; then
  while read -r name address sum; do
    fetch "$name" "$address" "$sum"
  done < "$web/sources.txt"
  patch -d "$work/src/lua-5.1.5" -p1 < "$web/lua-5.1.5-luajit-syntax.patch"
  touch "$work/src/ready"
fi

emcmake cmake -S "$web" -B "$work/obj" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DLUA_SOURCE="$work/src/lua-5.1.5/src" \
  -DPHYSFS_SOURCE="$(echo "$work"/src/physfs-*)" \
  -DZLIB_SOURCE="$(echo "$work"/src/zlib-*/)" \
  -DBOOST_INCLUDE="$(echo "$work"/src/boost_*/)"
ninja -C "$work/obj"

rm -rf "$work/things"
mkdir -p "$work/things/860" "$out/sprites"
cp "$things/860/Tibia.dat" "$things/860/Tibia.otfi" "$work/things/860/"
python3 "$web/tools/split_spr.py" "$things/860/Tibia.spr" "$work/things/860/Tibia.spr" "$out/sprites"
python3 "$web/tools/package_data.py" "$client" "$work/things" "$out/data.zip"
cp "$work"/obj/backpackot.{js,wasm} "$out/"
# browsers keep sprite files for a week: a new Tibia.spr needs new addresses
sprites=$(md5sum "$things/860/Tibia.spr" | cut -c1-8)
sed "s/@SPRITES@/$sprites/" "$web/shell.html" > "$out/index.html"
cp "$web"/{icon,apple-touch-icon,wordmark}.png "$web/loading.jpg" "$web/app.webmanifest" "$out/"
gzip -9nkf "$out/backpackot.js" "$out/backpackot.wasm"  # for nginx's gzip_static
