#!/bin/sh
# Fast incremental build of capwap-wtp, bypassing OpenWrt's top-level make
# (which re-evaluates the whole package graph every time and costs several
# seconds even when nothing changed). Only recompiles changed objects and
# repackages the .apk from the already-staged files.
set -e

PKG=/builder/build_dir/target-x86_64_musl/capwap-wtp-0.1.1
TC=/builder/staging_dir/toolchain-x86_64_gcc-14.3.0_musl
TGT=/builder/staging_dir/target-x86_64_musl
PKG_VERSION=0.1.1
PKG_RELEASE=1

cd "$PKG"
export STAGING_DIR="$TC"
export PATH="$TC/bin:$PATH"
CFLAGS="-Os -pipe -fno-caller-saves -fno-plt -fhonour-copts -ffile-prefix-map=$(pwd)=capwap-wtp-0.1.1 -Wl,-z,max-page-size=4096 -Wformat -Werror=format-security -fstack-protector -D_FORTIFY_SOURCE=1 -Wl,-z,now -Wl,-z,relro -Wl,-z,pack-relative-relocs"
export CFLAGS

# 0) Sync the source snapshot from the live host mount into the build dir.
#    OpenWrt's Build/Prepare tars the source once; the build dir is a copy, so
#    host edits never reach it on their own. Re-run that tar-sync here so edits
#    are picked up, while the already-built *.o files and OpenWrt's package
#    staging trees (ipkg-* / apk-*) are excluded and stay for incrementality.
rsync -a --delete --exclude=build --exclude='*.o' --exclude=.git \
    --exclude='ipkg-*' --exclude='apk-*' \
    /src/capwap-wtp/ . || tar --exclude=build --exclude='*.o' --exclude=.git \
    --exclude='ipkg-*' --exclude='apk-*' \
    -cf - -C /src/capwap-wtp . | tar -xf -
rm -f common/pcap.c

# 1) Compile only changed objects and link the binary.
make CC="$TC/bin/x86_64-openwrt-linux-musl-gcc -DCW_OPENWRT" \
     AR="$TC/bin/x86_64-openwrt-linux-musl-gcc-ar" \
     PLATFORM=openwrt \
     CPPFLAGS="-I$TC/usr/include -I$TC/include -I$TC/include/fortify" \
     LDFLAGS="-L$TC/usr/lib -L$TC/lib -L$TGT/usr/lib -zmax-page-size=4096 -znow -zrelro -zpack-relative-relocs"

# 2) Refresh the installed binary in the package staging tree.
IPKG="$PKG/ipkg-x86_64/capwap-wtp"
install -m0755 "$PKG/build/wtp" "$IPKG/usr/sbin/capwap-wtp"

# 3) Refresh the packaged file list and repackage the .apk.
( cd "$IPKG" && find . -type f,l -printf "/%P\n" | sort > "$IPKG/lib/apk/packages/capwap-wtp.list" )
OUT=/builder/bin/packages/x86_64/capwap
mkdir -p "$OUT"
STAGING_DIR_HOST=/builder/staging_dir/host \
/builder/staging_dir/host/bin/fakeroot /builder/staging_dir/host/bin/apk mkpkg \
    --info "name:capwap-wtp" \
    --info "version:$PKG_VERSION-r$PKG_RELEASE" \
    --info "description:RFC 5415/5416 CAPWAP Wireless Termination Point (WTP) daemon for OpenWrt." \
    --info "arch:x86_64" \
    --info "license:" \
    --info "origin:/feeds-src/wtp" \
    --info "url:" \
    --info "maintainer:" \
    --info "provides:capwap-wtp-any" \
    --script "post-install:$PKG/apk-x86_64/capwap-wtp/post-install" \
    --script "post-upgrade:$PKG/apk-x86_64/capwap-wtp/post-upgrade" \
    --script "pre-deinstall:$PKG/apk-x86_64/capwap-wtp/pre-deinstall" \
    --info "depends:libc libuci20250120 libubus20251202" \
    --files "$IPKG" \
    --output "$OUT/capwap-wtp-$PKG_VERSION-r$PKG_RELEASE.apk"

# 4) Copy to the host ./build dir.
cp "$OUT/capwap-wtp-$PKG_VERSION-r$PKG_RELEASE.apk" /out/