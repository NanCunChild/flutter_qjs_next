#!/usr/bin/env sh
# Copy the native bridge (every top-level cxx/ffi*.cpp and cxx/ffi*.h) and QuickJS
# from cxx/ into the Apple Swift Package Manager trees, removing bridge files
# that no longer exist in cxx/, and set CONFIG_VERSION in each Package.swift
# from cxx/quickjs/VERSION.txt. Edit cxx/ only, then run this script.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
version=$(cat "$root/cxx/quickjs/VERSION.txt")

for platform in ios macos
do
  sources="$root/$platform/flutter_qjs_next/Sources/flutter_qjs_next"
  # Only the bridge's own top-level ffi*.cpp / ffi*.h files are managed here;
  # FlutterQjsPlugin.{h,m} and include/ belong to the Apple plugin itself.
  for stale in "$sources"/ffi*.cpp "$sources"/ffi*.h
  do
    [ -e "$stale" ] || continue
    [ -e "$root/cxx/$(basename "$stale")" ] || rm "$stale"
  done
  for file in "$root"/cxx/ffi*.cpp "$root"/cxx/ffi*.h
  do
    cp "$file" "$sources/"
  done
  rm -rf "$sources/quickjs"
  cp -R "$root/cxx/quickjs" "$sources/quickjs"

  manifest="$root/$platform/flutter_qjs_next/Package.swift"
  sed "s/\.define(\"CONFIG_VERSION\", to: \"\\\\\"[^\"\\\\]*\\\\\"\")/.define(\"CONFIG_VERSION\", to: \"\\\\\"$version\\\\\"\")/" \
    "$manifest" > "$manifest.tmp"
  # Overwrite in place so the file keeps its mode.
  cat "$manifest.tmp" > "$manifest"
  rm "$manifest.tmp"
done

printf '%s\n' "native sources synchronized (QuickJS $version)"
