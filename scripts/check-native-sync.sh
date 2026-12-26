#!/usr/bin/env sh
# Check that the Apple Swift Package Manager trees match cxx/, the single
# source of truth for the native bridge and QuickJS. Regenerate them with
# scripts/sync-native.sh. Run by CI (.github/workflows/ci.yml).
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
version=$(cat "$root/cxx/quickjs/VERSION.txt")
status=0

for platform in ios macos
do
  sources="$root/$platform/flutter_qjs_next/Sources/flutter_qjs_next"
  # Compare the bridge's ffi*.cpp / ffi*.h files in both directions so a
  # file added to, renamed in, or removed from cxx/ cannot go unnoticed.
  for file in "$root"/cxx/ffi*.cpp "$root"/cxx/ffi*.h
  do
    name=$(basename "$file")
    if [ -e "$sources/$name" ]; then
      cmp "$file" "$sources/$name" || status=1
    else
      printf '%s\n' "$sources/$name: missing (present in cxx/)"
      status=1
    fi
  done
  for file in "$sources"/ffi*.cpp "$sources"/ffi*.h
  do
    [ -e "$file" ] || continue
    name=$(basename "$file")
    if [ ! -e "$root/cxx/$name" ]; then
      printf '%s\n' "$file: stale (not present in cxx/)"
      status=1
    fi
  done
  # -r also reports files present on only one side.
  diff -rq "$root/cxx/quickjs" "$sources/quickjs" || status=1

  manifest="$root/$platform/flutter_qjs_next/Package.swift"
  if grep 'CONFIG_VERSION' "$manifest" | grep -vq "\\\\\"$version\\\\\""; then
    printf '%s\n' "$manifest: CONFIG_VERSION differs from cxx/quickjs/VERSION.txt ($version)"
    status=1
  fi
done

if [ "$status" -ne 0 ]; then
  printf '%s\n' 'native sources are out of sync: run scripts/sync-native.sh'
  exit 1
fi
printf '%s\n' 'native sources are synchronized'
