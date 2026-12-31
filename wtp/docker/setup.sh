#!/bin/sh
# Download and install the full OpenWrt SDK so the WTP package can actually be
# compiled from source. The stock `openwrt/sdk:x86-64-openwrt-25.12` image is
# provisioned from an *imagebuilder* tarball (see /builder/setup.sh there) which
# ships a cross toolchain but NO package source tree. Without the tree there is
# no `package/network/config/uci` -> libuci, so <uci.h> never exists and the wtp
# build fails with `uci.h: No such file or directory`.
#
# This script pins the matching *SDK* release and unpacks it over /builder so a
# full package/src build environment (incl. libuci/libubus) is available.

set -e

# ---------------------------------------------------------------------------
# Inputs (override via env if needed)
# ---------------------------------------------------------------------------
TARGET="${TARGET:-x86/64}"
TARGET_PLATFORM="${TARGET_PLATFORM:-x86-64}"
VERSION_PATH="${VERSION_PATH:-releases/25.12.0}"
FILE_HOST="${FILE_HOST:-https://downloads.openwrt.org}"
BUILDER="${BUILDER:-/builder}"
# Toolchain flavour baked into the 25.12.0 x86/64 SDK archive.
DOWNLOAD_FILE="${DOWNLOAD_FILE:-sdk-25.12.0-${TARGET_PLATFORM}_gcc-14.3.0_musl.Linux-x86_64.tar.zst}"
DOWNLOAD_PATH="$VERSION_PATH/targets/$TARGET"

cd "$BUILDER"

# ---------------------------------------------------------------------------
# Fetch the release checksums and verify the GPG signature
# ---------------------------------------------------------------------------
wget -nv "$FILE_HOST/$DOWNLOAD_PATH/sha256sums" -O sha256sums.sdk
wget -nv "$FILE_HOST/$DOWNLOAD_PATH/sha256sums.asc" -O sha256sums.asc

if ls keys/*.asc >/dev/null 2>&1; then
    gpg --import keys/*.asc 2>/dev/null
    gpg --with-fingerprint --verify sha256sums.asc sha256sums.sdk 2>/dev/null \
        || echo "WARN: GPG signature could not be verified (relying on sha256 instead)" >&2
    rm -rf keys
else
    echo "WARN: no release signing keys present; verifying via sha256 only" >&2
fi

# ---------------------------------------------------------------------------
# Locate the exact archive, download it and verify its checksum
# ---------------------------------------------------------------------------
file_name="$(grep "$DOWNLOAD_FILE" sha256sums.sdk | cut -d "*" -f 2)"
if [ -z "$file_name" ]; then
    echo "No archive matching '$DOWNLOAD_FILE' in $DOWNLOAD_PATH" >&2
    exit 1
fi

wget -nv "$FILE_HOST/$DOWNLOAD_PATH/$file_name"

grep -F "$file_name" sha256sums.sdk > sha256sums.sdk.min
sha256sum -c sha256sums.sdk.min

rm -v sha256sums.sdk sha256sums.sdk.min sha256sums.asc

# ---------------------------------------------------------------------------
# Replace the imagebuilder contents with the full SDK tree. Wipe the parts the
# imagebuilder lays down that a real SDK does not (bin/, target/, exit "keys");
# the SDK tarball supplies its own copy of everything else (staging_dir; etc.).
# ---------------------------------------------------------------------------
rm -rf bin target
tar xf "$file_name" --strip=1 --no-same-owner -C .
rm -v "$file_name"