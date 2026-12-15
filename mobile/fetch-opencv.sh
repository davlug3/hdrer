#!/usr/bin/env sh
# Pinned official mobile SDKs with published SHA256 digests.
set -eu
cd "$(dirname "$0")"
case "${1:-}" in
 android) suffix=android-sdk; sha=24db86c14db3246bff8a8adc2ed97d59c8227a11c7a32bed189f2c2c04e552a4 ;;
 ios) suffix=ios-framework; sha=6fe1e1deda814e9f7eb6ca3e1b22289037c88738bdc81daf6f705813e8ae7e1c ;;
 *) echo 'Usage: fetch-opencv.sh android|ios' >&2; exit 2 ;;
esac
version=5.1.0
asset="opencv-$version-$suffix.zip"
mkdir -p vendor
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
curl --fail --location --retry 3 "https://github.com/opencv/opencv/releases/download/$version/$asset" -o "$tmp/$asset"
if command -v sha256sum >/dev/null 2>&1; then
 (cd "$tmp"; printf '%s  %s\n' "$sha" "$asset" | sha256sum -c -)
else
 (cd "$tmp"; printf '%s  %s\n' "$sha" "$asset" | shasum -a 256 -c -)
fi
mkdir -p "vendor/$1"
unzip -qo "$tmp/$asset" -d "vendor/$1"
