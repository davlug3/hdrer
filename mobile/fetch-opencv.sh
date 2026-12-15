#!/usr/bin/env sh
# Pinned official mobile SDKs with published SHA256 digests.
set -eu
cd "$(dirname "$0")"
case "${1:-}" in
 android) suffix=android-sdk; sha=fab645f6b42e4f02ed43e57191cab37b00b861d13191afa34d68fc9f3d8ff763 ;;
 ios) suffix=ios-framework; sha=1e83edcd3e482228f5c2348a7ceafd72efd614b6578e68f610cd0898c6df95d1 ;;
 *) echo 'Usage: fetch-opencv.sh android|ios' >&2; exit 2 ;;
esac
version=4.11.0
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
