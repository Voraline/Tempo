#!/bin/sh
set -e
Here="$(cd "$(dirname "$0")" && pwd)"
Luau="${LUAU:-luau}"
rm -rf "$Here/build"
mkdir -p "$Here/build"
for File in Codec Interpolation Snapshots Estimator Mounts AnimationState HumanoidState Stats; do
	sed -E 's/require\(script\.Parent\.([A-Za-z]+)\)/require(".\/\1")/' "$Here/../src/$File.luau" > "$Here/build/$File.luau"
done
cd "$Here"
"$Luau" --codegen Run.luau
"$Luau" Run.luau
rm -rf "$Here/build"
