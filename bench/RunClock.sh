#!/bin/sh
set -e
Here="$(cd "$(dirname "$0")" && pwd)"
Luau="${LUAU:-luau}"
rm -rf "$Here/build"
mkdir -p "$Here/build"
cp "$Here/../src/Estimator.luau" "$Here/build/Estimator.luau"
cd "$Here"
"$Luau" Clock.luau
rm -rf "$Here/build"
