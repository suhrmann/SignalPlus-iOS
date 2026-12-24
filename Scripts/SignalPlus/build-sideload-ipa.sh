#!/usr/bin/env bash
#
# Fork addition (not part of upstream Signal-iOS).
#
# Builds an unsigned Signal+ IPA for sideloading (AltStore, SideStore, …).
# The IPA carries no team ID and no provisioning profile: the sideloading
# tool signs it with the installer's own Apple ID. Binaries are signed ad hoc
# only to carry their entitlements (App Group, keychain group, …), which the
# sideloading tool reads to set up the installer's App IDs.
#
#   Scripts/SignalPlus/build-sideload-ipa.sh [output-dir]
#
# Output: <output-dir>/SignalPlus.ipa (default output-dir: build/sideload).

set -euo pipefail

cd "$(dirname "$0")/../.."

# Neutral bundle ID prefix: sideloading tools rewrite it on install anyway.
PREFIX="io.github.signalplus"
OUT="${1:-build/sideload}"
# Outside the home folder: Swift packages compile their checkout paths into the app.
DERIVED="${TMPDIR:-/tmp}/signalplus-sideload"

rm -rf "$OUT" "$DERIVED"
mkdir -p "$OUT"

echo "Building App Store Release (unsigned)…"
# User.xcconfig would set a personal team and prefix: the command-line settings override it.
mkdir -p "$DERIVED"
LOG="$DERIVED/xcodebuild.log"
trap '[[ -f "$LOG" ]] && grep -E "error:" "$LOG" | sort -u | head -n 40 >&2' ERR
# Fetch the Swift packages exactly as pinned in the workspace's Package.resolved.
# Large clones (libsignal, ringrtc) sometimes drop: try three times.
for attempt in 1 2 3; do
  if xcodebuild \
      -workspace Signal.xcworkspace \
      -scheme Signal \
      -derivedDataPath "$DERIVED" \
      -onlyUsePackageVersionsFromResolvedFile \
      -resolvePackageDependencies > "$LOG" 2>&1; then
    break
  fi
  [[ $attempt -eq 3 ]] && false
  echo "Resolving packages failed (attempt $attempt), retrying…"
  sleep 10
done
xcodebuild \
  -workspace Signal.xcworkspace \
  -scheme Signal \
  -configuration "App Store Release" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" \
  -disableAutomaticPackageResolution \
  SIGNAL_BUNDLEID_PREFIX="$PREFIX" \
  OTHER_SWIFT_FLAGS="\$(inherited) -file-prefix-map $PWD=." \
  OTHER_CFLAGS="\$(inherited) -ffile-prefix-map=$PWD=." \
  DEVELOPMENT_TEAM="" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  -archivePath "$DERIVED/Signal.xcarchive" \
  archive >> "$LOG" 2>&1
trap - ERR
tail -n 3 "$LOG"

# An archive, unlike a plain build, strips local symbols (with their source paths).
APP="$DERIVED/Signal.xcarchive/Products/Applications/Signal.app"
[[ -d "$APP" ]] || { echo "error: $APP not found" >&2; exit 1; }

# Entitlements from the source files, with build variables filled in.
# Dropped: CarPlay (Apple grants it per developer account, a sideloader can't
# have it) and the unused iCloud keys.
make_entitlements() {
  local source="$1" target="$2"
  sed -e "s/\$(SIGNAL_BUNDLEID_PREFIX)/$PREFIX/g" \
      -e 's/\$(AppIdentifierPrefix)//g' \
      -e 's/\$(TeamIdentifierPrefix)//g' \
      -e 's/\$(CFBundleIdentifier)/'"$PREFIX"'.signal/g' \
      "$source" > "$target"
  for key in com.apple.developer.carplay-communication \
             com.apple.developer.icloud-container-identifiers \
             com.apple.developer.ubiquity-kvstore-identifier; do
    plutil -remove "$key" "$target" 2>/dev/null || true
  done
  plutil -lint -s "$target"
}

ENT_DIR="$DERIVED/entitlements"
mkdir -p "$ENT_DIR"
make_entitlements Signal/Signal.entitlements "$ENT_DIR/Signal.entitlements"
for ext in SignalNSE SignalShareExtension SignalSiri; do
  make_entitlements "$ext/$ext.entitlements" "$ENT_DIR/$ext.entitlements"
done

echo "Signing ad hoc…"
# Inside out: frameworks, then extensions, then the app.
find "$APP" -depth \( -name '*.framework' -o -name '*.dylib' \) -print0 |
  while IFS= read -r -d '' item; do codesign -f -s - "$item"; done
for ext in SignalNSE SignalShareExtension SignalSiri; do
  codesign -f -s - --entitlements "$ENT_DIR/$ext.entitlements" "$APP/PlugIns/$ext.appex"
done
codesign -f -s - --entitlements "$ENT_DIR/Signal.entitlements" "$APP"

echo "Checking for personal data…"
# Nothing from this machine's user or signing setup may end up in the IPA.
needles=("$HOME" "$(id -un)")
if [[ -f Config/User.xcconfig ]]; then
  while IFS='=' read -r key value; do
    value="$(echo "$value" | xargs)"
    [[ -n "$value" ]] && needles+=("$value")
  done < <(grep -E '^\s*(DEVELOPMENT_TEAM|SIGNAL_BUNDLEID_PREFIX)\s*=' Config/User.xcconfig)
fi
found=0
for needle in "${needles[@]}"; do
  # The GitHub runner's user and home are generic.
  [[ "$needle" == "runner" || "$needle" == "/Users/runner" ]] && continue
  if grep -rlaF -- "$needle" "$APP" >/dev/null; then
    echo "error: the app contains personal data (see 'grep -rlaF' for a value from User.xcconfig or this user)" >&2
    found=1
  fi
done
[[ $found -eq 0 ]] || exit 1

echo "Packaging…"
STAGE="$DERIVED/ipa"
rm -rf "$STAGE" && mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
(cd "$STAGE" && zip -qry ../SignalPlus.ipa Payload)
mv "$DERIVED/SignalPlus.ipa" "$OUT/SignalPlus.ipa"
cp "$APP/AppIcon60x60@2x.png" "$OUT/icon.png"
cp -R "$ENT_DIR" "$OUT/entitlements"
cp "$APP/Info.plist" "$OUT/Info.plist"

echo "Done: $OUT/SignalPlus.ipa ($(du -h "$OUT/SignalPlus.ipa" | cut -f1))"
