#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
#
# Builds a self-contained .app + .dmg for distribution.
#
# Steps:
#  1. xcodebuild Release -> mRemoteNXT.app linked to /opt/homebrew/... dylibs
#  2. Recursively copy every /opt/homebrew/... and /usr/local/... dylib into
#     mRemoteNXT.app/Contents/Frameworks/, rewriting install names with
#     install_name_tool so the bundle has no external Homebrew dependency.
#  3. Take the debug information, with the folders of this Mac in it, out of what
#     is built here. The .dSYM files that go with it stay next to the .dmg.
#  4. Sign every bundled dylib AND the main app with Developer ID + hardened
#     runtime + secure timestamp + entitlements. Falls back to ad-hoc signing
#     when the Developer ID cert is not present (local dev builds).
#  5. Wrap into a drag-to-Applications .dmg via hdiutil.
#  6. Sign the .dmg, submit to Apple notary service, staple the ticket and
#     verify Gatekeeper acceptance. Skipped on ad-hoc builds.
#
# Usage: ./build/package.sh [version]
#   version defaults to v0.1.0-alpha
#
# Notarization requires a stored keychain profile named "mRemoteNXT-notary":
#   xcrun notarytool store-credentials mRemoteNXT-notary \
#       --apple-id <your-apple-id> --team-id FU62DHV366 --password <app-pwd>

set -euo pipefail

VERSION="${1:-v0.1.0-alpha}"
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_ROOT/.build-release"
DIST_DIR="$PROJECT_ROOT/.dist"
APP_NAME="mRemoteNXT"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
ENTITLEMENTS="$PROJECT_ROOT/build/entitlements.plist"

# Signing config.
#   DEVELOPER_ID="-"   -> ad-hoc (no Apple identity at all)
#   SKIP_NOTARIZE=1    -> sign with the Developer ID but don't send it to Apple.
#     For local test builds: notarization is the slow part, and a locally built app
#     doesn't need it (quarantine is stripped on install anyway) — but the signing
#     IDENTITY must stay the same as the released app, otherwise Sparkle refuses to
#     update it and the app has to be reinstalled by hand.
DEVELOPER_ID="${DEVELOPER_ID:-Developer ID Application: Vtun Hardware SRL (FU62DHV366)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-mRemoteNXT-notary}"

# Detect whether the Developer ID cert is actually present. If not, fall back
# to ad-hoc signing and skip notarization (useful for local builds).
SIGN_MODE="adhoc"
if [ "$DEVELOPER_ID" != "-" ] && \
   security find-identity -v -p codesigning | grep -qF "$DEVELOPER_ID"; then
    SIGN_MODE="developer-id"
fi

cd "$PROJECT_ROOT"

echo "==> Cleaning previous output"
# Retry: if a Finder window is looking at one of these directories, Finder drops a fresh
# .DS_Store into it while rm is still walking the tree, and the closing rmdir fails with
# "Directory not empty". Under set -e that aborted the whole release at its first step.
# A second pass finds the directory as good as empty and wins.
for _ in 1 2 3; do
    rm -rf "$BUILD_DIR" "$DIST_DIR" 2>/dev/null && break
done
rm -rf "$BUILD_DIR" "$DIST_DIR"   # a failure here is real; let set -e stop us
mkdir -p "$DIST_DIR"

echo "==> Generating Xcode project"
xcodegen generate >/dev/null

# FreeRDP's log macros put the path of the source file (__FILE__) into the program. With
# this flag it is App/RDP/RDPCore.c, not where that file is on this Mac.
SOURCE_PATHS='"-fmacro-prefix-map=$(SRCROOT)/="'

echo "==> Building Release (sign mode: $SIGN_MODE)"
if [ "$SIGN_MODE" = "developer-id" ]; then
    # Build unsigned; we sign by hand after install_name_tool surgery anyway.
    # SwiftTerm runs a build tool plugin (SwiftTermBuildInfoPlugin); xcodebuild refuses an
    # unapproved plugin outside the Xcode UI, so it is let through here as it is in CI.
    # Hardened Runtime is enabled at codesign time via --options runtime.
    xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" \
      -configuration Release -derivedDataPath "$BUILD_DIR" -skipPackagePluginValidation \
      CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES OTHER_CFLAGS="\$(inherited) $SOURCE_PATHS" \
      build >/dev/null
else
    xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" \
      -configuration Release -derivedDataPath "$BUILD_DIR" -skipPackagePluginValidation \
      CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=YES OTHER_CFLAGS="\$(inherited) $SOURCE_PATHS" \
      build >/dev/null
fi

APP="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
[ -d "$APP" ] || { echo "ERROR: built app not found at $APP"; exit 1; }
echo "    Built: $APP"

# Stage the .app in DIST_DIR (we mutate it).
cp -R "$APP" "$DIST_DIR/$APP_NAME.app"
APP="$DIST_DIR/$APP_NAME.app"
FRAMEWORKS="$APP/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"

echo "==> Resolving and bundling Homebrew dylibs (recursive)"

is_external() {
  local p="$1"
  case "$p" in
    /opt/homebrew/*|/usr/local/*) return 0 ;;
    *) return 1 ;;
  esac
}

resolve() { python3 -c "import os,sys;print(os.path.realpath(sys.argv[1]))" "$1"; }

# bash 3.2 on macOS has no associative arrays; use plain files as sets.
SEEN_FILE="$(mktemp -t mrng_seen.XXXXXX)"
QUEUE_FILE="$(mktemp -t mrng_queue.XXXXXX)"
trap 'rm -f "$SEEN_FILE" "$QUEUE_FILE"' EXIT

mark_seen() { echo "$1" >> "$SEEN_FILE"; }
is_seen()   { grep -Fxq "$1" "$SEEN_FILE" 2>/dev/null; }

seed_from() {
  local bin="$1"
  local line dep real
  while IFS= read -r line; do
    dep="$(echo "$line" | awk '{print $1}')"
    if is_external "$dep"; then
      real="$(resolve "$dep")"
      if ! is_seen "$real"; then
        mark_seen "$real"
        echo "$real" >> "$QUEUE_FILE"
      fi
    fi
  done < <(otool -L "$bin" | tail -n +2)
}

MAIN_BIN="$APP/Contents/MacOS/$APP_NAME"
seed_from "$MAIN_BIN"

processed=0
while :; do
  total=$(wc -l < "$QUEUE_FILE" | tr -d ' ')
  [ "$processed" -ge "$total" ] && break
  processed=$((processed+1))
  dep="$(sed -n "${processed}p" "$QUEUE_FILE")"
  seed_from "$dep"
done

count=$(wc -l < "$QUEUE_FILE" | tr -d ' ')
echo "    Found $count external dylibs to bundle"

while IFS= read -r src; do
  base="$(basename "$src")"
  if [ ! -f "$FRAMEWORKS/$base" ]; then
    cp "$src" "$FRAMEWORKS/$base"
    chmod u+w "$FRAMEWORKS/$base"
  fi
done < "$QUEUE_FILE"

# OpenSSL legacy provider — NOT a link-time dependency (loaded at runtime via
# OSSL_PROVIDER_load in RDPCore.c), so the recursive resolver above never sees
# it. Bundle it by hand into Frameworks/ (flat, so the rewrite + sign loops
# below treat it like any other bundled dylib). It supplies MD4, which NTLM /
# NLA needs to authenticate against non-AD (workgroup) Windows hosts such as an
# EC2 Windows instance; without it RDP dies at NLA with a misleading
# ERRCONNECT_CONNECT_TRANSPORT_FAILED. RDPClient.initCrypto points OpenSSL's
# module search path at Frameworks/ at launch. Taken from openssl@4, the OpenSSL
# that FreeRDP and project.yml link: a provider only loads into the libcrypto it
# was built for.
OSSL_LEGACY_PATH=/opt/homebrew/opt/openssl@4/lib/ossl-modules/legacy.dylib
OSSL_LEGACY_SRC="$(resolve "$OSSL_LEGACY_PATH")"
if [ -f "$OSSL_LEGACY_SRC" ]; then
  cp "$OSSL_LEGACY_SRC" "$FRAMEWORKS/legacy.dylib"
  chmod u+w "$FRAMEWORKS/legacy.dylib"
  echo "    Bundled OpenSSL legacy provider (MD4 for NTLM): legacy.dylib"
else
  echo "ERROR: OpenSSL legacy provider not found at $OSSL_LEGACY_PATH"
  echo "       RDP NTLM auth to non-AD Windows hosts would break. Install openssl@4 (brew install openssl@4)."
  exit 1
fi

# One OpenSSL in the app. FreeRDP, LibVNCClient and RDPCore.c share it, and the legacy
# provider above loads into it. A second libcrypto here means some bundled dylib still
# links another OpenSSL: two copies in one process, with MD4 available in only one.
CRYPTO_LIBS="$(cd "$FRAMEWORKS" && ls libcrypto.*.dylib 2>/dev/null | tr '\n' ' ')"
if [ "$CRYPTO_LIBS" != "libcrypto.4.dylib " ]; then
  echo "ERROR: expected exactly one libcrypto (libcrypto.4.dylib) in Frameworks, found: ${CRYPTO_LIBS:-none}"
  exit 1
fi

echo "==> Rewriting install names with install_name_tool"

for lib in "$FRAMEWORKS"/*.dylib; do
  base="$(basename "$lib")"
  install_name_tool -id "@rpath/$base" "$lib" 2>/dev/null || true
  while IFS= read -r line; do
    dep="$(echo "$line" | awk '{print $1}')"
    [ "$dep" = "$lib" ] && continue
    if is_external "$dep"; then
      install_name_tool -change "$dep" "@rpath/$(basename "$(resolve "$dep")")" "$lib" 2>/dev/null || true
    fi
  done < <(otool -L "$lib" | tail -n +2)
done

while IFS= read -r line; do
  dep="$(echo "$line" | awk '{print $1}')"
  if is_external "$dep"; then
    install_name_tool -change "$dep" "@rpath/$(basename "$(resolve "$dep")")" "$MAIN_BIN" 2>/dev/null || true
  fi
done < <(otool -L "$MAIN_BIN" | tail -n +2)

EXISTING_RPATHS="$(otool -l "$MAIN_BIN" | awk '/LC_RPATH/{flag=1;next} flag && /path /{print $2; flag=0}')"
for rp in $EXISTING_RPATHS; do
  case "$rp" in
    /opt/homebrew/*|/usr/local/*) install_name_tool -delete_rpath "$rp" "$MAIN_BIN" 2>/dev/null || true ;;
  esac
done
if ! echo "$EXISTING_RPATHS" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$MAIN_BIN"
fi

echo "==> Taking the debug information out"
# A Release build still lists the folder of every object file it was linked from. strip -S
# takes that list out and leaves the names of the functions, so a crash report that somebody
# attaches to an issue can be read as it is. The .dSYM files add the file and the line. They
# are kept for that and never published: they hold the same folders.
APPEX="$APP/Contents/PlugIns/RemoteClipboard.appex"
for bundle in "$APP" "$APPEX"; do
  name="$(basename "$bundle")"
  cp -R "$BUILD_DIR/Build/Products/Release/$name.dSYM" "$DIST_DIR/"
  SAID="$(xcrun strip -S "$bundle/Contents/MacOS/${name%.*}" 2>&1)" \
    || { echo "ERROR: strip failed on $name: $SAID"; exit 1; }
done

# Sanity checks before signing. (Xcode writes /private/tmp as /tmp.)
echo "==> Verifying no folder of this Mac is named"
NAMED="$(LC_ALL=C grep -rlaF -e "${PROJECT_ROOT#/private}" -e "$HOME/" "$APP" || true)"
if [ -n "$NAMED" ]; then
  echo "ERROR: these files say where the app was built:"
  echo "$NAMED"
  exit 1
fi
echo "    OK — nothing in the bundle says where it was built"

echo "==> Verifying no Homebrew leaks"
LEAKS="$(otool -L "$MAIN_BIN" | tail -n +2 | awk '{print $1}' | grep -E '^/opt/|^/usr/local/' || true)"
if [ -n "$LEAKS" ]; then
  echo "ERROR: main binary still references Homebrew paths:"
  echo "$LEAKS"
  exit 1
fi
for lib in "$FRAMEWORKS"/*.dylib; do
  LEAKS="$(otool -L "$lib" | tail -n +2 | awk '{print $1}' | grep -E '^/opt/|^/usr/local/' || true)"
  if [ -n "$LEAKS" ]; then
    echo "ERROR: $(basename "$lib") still references Homebrew paths:"
    echo "$LEAKS"
    exit 1
  fi
done
echo "    OK — bundle is self-contained"

if [ "$SIGN_MODE" = "developer-id" ]; then
    echo "==> Signing bundle with Developer ID + hardened runtime"
    # Sign every bundled dylib first (inside-out), then the main binary, then
    # the .app wrapper with entitlements. --options runtime enables Hardened
    # Runtime; --timestamp embeds an Apple secure timestamp (required for
    # notarization).
    for lib in "$FRAMEWORKS"/*.dylib; do
        codesign --force --sign "$DEVELOPER_ID" \
                 --options runtime --timestamp \
                 "$lib"
    done

    # Sparkle.framework: Xcode embeds it ad-hoc signed, but its nested XPC
    # services + helper tools must be re-signed with our Developer ID (inside-out,
    # deepest first, framework last) or notarization rejects the nested code.
    # Never use --deep here: it would clobber the Downloader XPC's own entitlement.
    # The versioned dir is "B" (Sparkle's current framework version), not "A".
    SPARKLE_FW="$FRAMEWORKS/Sparkle.framework"
    if [ -d "$SPARKLE_FW" ]; then
        echo "    Signing Sparkle.framework (inside-out)"
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
                 "$SPARKLE_FW/Versions/B/XPCServices/Installer.xpc"
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
                 --preserve-metadata=entitlements \
                 "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc"
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
                 "$SPARKLE_FW/Versions/B/Autoupdate"
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
                 "$SPARKLE_FW/Versions/B/Updater.app"
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
                 "$SPARKLE_FW"
    fi

    # The File Provider extension carries its own entitlements (sandbox + the app group it
    # shares with the app), so it is signed on its own and before the app that contains it.
    if [ -d "$APPEX" ]; then
        echo "    Signing RemoteClipboard.appex"
        codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp \
                 --entitlements "$PROJECT_ROOT/FileProvider/RemoteClipboard.entitlements" \
                 "$APPEX"
    fi

    codesign --force --sign "$DEVELOPER_ID" \
             --options runtime --timestamp \
             --entitlements "$ENTITLEMENTS" \
             "$MAIN_BIN"
    codesign --force --sign "$DEVELOPER_ID" \
             --options runtime --timestamp \
             --entitlements "$ENTITLEMENTS" \
             "$APP"

    echo "==> Verifying signature"
    codesign --verify --deep --strict --verbose=2 "$APP"
else
    echo "==> Re-signing bundle (ad-hoc — no Developer ID present)"
    codesign --force --deep --sign - "$APP" 2>/dev/null
fi

echo "==> Building .dmg"
DMG_STAGE="$DIST_DIR/dmg_stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"

if [ "$SIGN_MODE" = "developer-id" ]; then
    cat > "$DMG_STAGE/INSTALL.txt" <<EOF
mRemoteNXT — install

1. Drag mRemoteNXT.app into the Applications folder shortcut.
2. Open mRemoteNXT.app from /Applications.

The app is signed and notarized by Apple — no Gatekeeper warning.

Sources: https://github.com/cremenescu/mRemoteNXT
License: GPL-2.0-or-later
EOF
else
    cat > "$DMG_STAGE/INSTALL.txt" <<EOF
mRemoteNXT — install

1. Drag mRemoteNXT.app into the Applications folder shortcut.
2. The first launch shows a Gatekeeper warning because the app is
   ad-hoc signed (no paid Apple Developer ID). To clear it, run once:

       xattr -dr com.apple.quarantine /Applications/mRemoteNXT.app

3. Open mRemoteNXT.app from /Applications.

Sources: https://github.com/cremenescu/mRemoteNXT
License: GPL-2.0-or-later
EOF
fi

rm -f "$DIST_DIR/$DMG_NAME"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" \
  -ov -format UDZO "$DIST_DIR/$DMG_NAME" >/dev/null

rm -rf "$DMG_STAGE"

if [ "$SIGN_MODE" = "developer-id" ]; then
    echo "==> Signing .dmg"
    codesign --force --sign "$DEVELOPER_ID" --timestamp "$DIST_DIR/$DMG_NAME"

    if [ "${SKIP_NOTARIZE:-0}" = "1" ]; then
        echo "==> SKIP_NOTARIZE=1 — signed with the Developer ID, not notarized."
        echo "    Local testing only; do NOT publish this .dmg."
        echo "==> Done (sign mode: developer-id, not notarized)"
        echo "    DMG: $DIST_DIR/$DMG_NAME"
        exit 0
    fi

    echo "==> Submitting to Apple notary service (this can take a few minutes)"
    if ! xcrun notarytool submit "$DIST_DIR/$DMG_NAME" \
            --keychain-profile "$NOTARY_PROFILE" \
            --wait; then
        echo "ERROR: notarization failed. Pull the log with:"
        echo "  xcrun notarytool history --keychain-profile $NOTARY_PROFILE"
        echo "  xcrun notarytool log <submission-id> --keychain-profile $NOTARY_PROFILE"
        exit 1
    fi

    echo "==> Stapling notarization ticket"
    xcrun stapler staple "$DIST_DIR/$DMG_NAME"

    echo "==> Verifying with Gatekeeper"
    spctl --assess --type open --context context:primary-signature -vv "$DIST_DIR/$DMG_NAME"

    # Sparkle appcast: sign the (notarized, stapled) DMG with the EdDSA private
    # key from the login keychain and emit appcast.xml. The enclosure points at
    # the GitHub release asset for this tag (binaries on GitHub, feed on our own
    # site). generate_appcast reads CFBundleVersion from the app inside the DMG,
    # so that must increment every release. The trailing slash on the prefix is
    # mandatory (RFC relative-URL resolution).
    SPARKLE_BIN="$BUILD_DIR/SourcePackages/artifacts/sparkle/Sparkle/bin"
    if [ -x "$SPARKLE_BIN/generate_appcast" ]; then
        echo "==> Generating Sparkle appcast"
        APPCAST_DIR="$DIST_DIR/appcast"
        rm -rf "$APPCAST_DIR"; mkdir -p "$APPCAST_DIR"
        cp "$DIST_DIR/$DMG_NAME" "$APPCAST_DIR/"
        "$SPARKLE_BIN/generate_appcast" \
            --download-url-prefix "https://github.com/cremenescu/mRemoteNXT/releases/download/$VERSION/" \
            "$APPCAST_DIR"
        # generate_appcast names the file after the SUFeedURL basename
        # (mremotenxt-appcast.xml), not "appcast.xml" — copy whatever xml it wrote.
        cp "$APPCAST_DIR"/*.xml "$DIST_DIR/mremotenxt-appcast.xml"
        echo "    appcast -> $DIST_DIR/mremotenxt-appcast.xml"
        echo "    Deploy it to cremenescu.ro at /assets/mremotenxt-appcast.xml (matches SUFeedURL)."
    else
        echo "    WARN: generate_appcast not found at $SPARKLE_BIN — appcast NOT generated"
    fi
fi

SIZE="$(du -h "$DIST_DIR/$DMG_NAME" | cut -f1)"
echo ""
echo "==> Done (sign mode: $SIGN_MODE)"
echo "    DMG: $DIST_DIR/$DMG_NAME ($SIZE)"
echo "    Debug files, for reading crash reports, not for upload: $DIST_DIR/*.dSYM"
echo "    Upload to GitHub release with:"
echo "      gh release upload $VERSION $DIST_DIR/$DMG_NAME --repo cremenescu/mRemoteNXT"
