#!/usr/bin/env sh
set -eu
cd "$(dirname "$0")"
${CXX:-c++} -std=c++17 -O2 raw_decode.cpp $(pkg-config --cflags --libs libraw) -o hdrer-raw-decode
echo "Built native/hdrer-raw-decode"
