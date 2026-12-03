#!/bin/sh
set -e
Here="$(cd "$(dirname "$0")" && pwd)"
Luau="${LUAU:-luau}"
rm -rf "$Here/build"
mkdir -p "$Here/build"
cp "$Here/../src/Codec.luau" "$Here/build/Codec.luau"
cd "$Here"
"$Luau" Bandwidth.luau
rm -rf "$Here/build"
