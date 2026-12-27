#!/usr/bin/env sh
set -eu

if [ -d "./cxx/" ]; then
    rm -r ./cxx
fi

mkdir ./cxx

# Every bridge translation unit and internal header (ffi*.cpp / ffi*.h). The
# QuickJS headers are flattened into ./cxx below, so rewrite the one nested
# include path.
for file in ../cxx/ffi*.cpp ../cxx/ffi*.h
do
  sed 's|#include "quickjs/quickjs.h"|#include "quickjs.h"|g' "$file" > "./cxx/$(basename "$file")"
done

cp -r ../cxx/quickjs/* ./cxx

# Never leave VERSION on Apple case-insensitive FS (clashes with C++ <version>)
rm -f ./cxx/VERSION ./cxx/version ./cxx/VERSION.txt ./cxx/version.txt

rm ./cxx/quickjs.c


quickjs_version=$(cat ../cxx/quickjs/VERSION.txt)

{
  printf '#define CONFIG_VERSION "%s"\n' "$quickjs_version"
  printf '#if defined(DEBUG) && DEBUG\n'
  printf '#define DUMP_LEAKS 1\n'
  printf '#endif\n'
  cat ../cxx/quickjs/quickjs.c
} > ./cxx/quickjs.c
