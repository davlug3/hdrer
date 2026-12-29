#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p vendor
cd vendor
version=0.22.3
sha=789f3c33466210a1a0907f747a97c715d21bbf4af712f257fcbbd90111b227e4
archive=LibRaw-$version.tar.gz
if [ ! -f "$archive" ]; then
  curl -fSL --retry 3 "https://www.libraw.org/data/$archive" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
if command -v sha256sum >/dev/null 2>&1; then
  printf '%s  %s\n' "$sha" "$archive" | sha256sum -c -
else
  printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c -
fi
mkdir -p libraw-src
tar -xzf "$archive" -C libraw-src --strip-components=1
cd libraw-src
# Use upstream compilation units, excluding samples and included fragments.
ruby -rdigest -e '
  make = File.read("Makefile.am").gsub(/\\\s*\n/, " ")
  match = make.match(/^lib_libraw_a_SOURCES\s*=([^\n]+)/) or abort "Missing LibRaw source list"
  sources = match[1].split
  abort "Invalid LibRaw source list" if sources.empty? || sources.any? { |s| !s.start_with?("src/") || !s.end_with?(".cpp") || !File.file?(s) }
  File.write("sources.txt", sources.join("\n") + "\n")
'
