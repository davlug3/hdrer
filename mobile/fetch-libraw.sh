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
python3 - "$archive" "$sha" <<'PY'
import hashlib, pathlib, sys
if hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest() != sys.argv[2]:
    sys.exit("LibRaw checksum mismatch")
PY
mkdir -p libraw-src
tar -xzf "$archive" -C libraw-src --strip-components=1
cd libraw-src
# Use the upstream compilation units, excluding samples and included fragments.
python3 - <<'PY'
from pathlib import Path
import re
make = Path('Makefile.am').read_text().replace(chr(92) + chr(10), ' ')
sources = re.search(r'^lib_libraw_a_SOURCES\s*=([^\n]+)', make, re.M)[1].split()
assert sources and all(s.startswith('src/') and s.endswith('.cpp') and Path(s).is_file() for s in sources)
Path('sources.txt').write_text('\n'.join(sources) + '\n')
PY
