#!/usr/bin/env bash
#
# release.sh — local release pipeline for Lupen.
# Author: jaden (2026/06/18)
#
# Builds a Release archive, signs it with Developer ID, notarizes + staples,
# packages a DMG, signs the DMG for Sparkle (EdDSA), and folds the new item
# into the appcast. Run from a Mac with Xcode 26 + your signing identity.
#
# ── One-time setup (see docs/RELEASING.md) ───────────────────────────────
#   1. Apple Developer ID Application certificate in your login keychain.
#   2. Notary credentials saved as a keychain profile:
#        xcrun notarytool store-credentials "<NOTARY_PROFILE>" \
#          --apple-id you@example.com --team-id <TEAMID> --password <app-pw>
#   3. Sparkle EdDSA keypair (private key stays in keychain):
#        <sparkle>/bin/generate_keys            # prints the public key
#      Pass the PUBLIC key as SPARKLE_PUBLIC_KEY — this script injects it (and
#      SUFeedURL) into the built app's Info.plist (custom keys aren't emitted
#      by GENERATE_INFOPLIST_FILE, so xcconfig INFOPLIST_KEY_* won't work).
#   4. Fill the CONFIG block below (or export the vars before running).
#
# Usage:
#   Tools/release.sh                 # uses MARKETING_VERSION from the xcconfig
#   APPCAST_BASE_URL=... Tools/release.sh
#
set -euo pipefail

# ── CONFIG — fill these (or export before running) ───────────────────────
DEVELOPER_ID="${DEVELOPER_ID:-Developer ID Application: YOUR NAME (TEAMID)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-lupen-notary}"
# Path to Sparkle's bin/ (sign_update, generate_appcast). After an SPM
# resolve it lives under DerivedData; override SPARKLE_BIN to pin it.
SPARKLE_BIN="${SPARKLE_BIN:-}"
# Sparkle EdDSA PUBLIC key (base64). Not stored in the repo — the design
# injects it into the built app's Info.plist at build time (here; CI from a
# secret). Get it once: "$SPARKLE_BIN/generate_keys -p".
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
# Where the published appcast + release assets are served from.
APPCAST_BASE_URL="${APPCAST_BASE_URL:-https://momoraul.github.io/Lupen}"

SCHEME="Lupen"
PROJECT="Lupen.xcodeproj"
APP_NAME="Lupen"
BUNDLE_ID="com.momoraul.lupen"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BUILD_DIR="$ROOT/build/release"
APPCAST_DIR="$ROOT/build/appcast"      # stage appcast.xml + DMG here, then publish

log() { printf "\033[1;36m▸ %s\033[0m\n" "$*"; }
die() { printf "\033[1;31m✗ %s\033[0m\n" "$*" >&2; exit 1; }

# ── Version ──────────────────────────────────────────────────────────────
VERSION="$(grep -E '^MARKETING_VERSION' Config/Shared.xcconfig | sed -E 's/.*= *//')"
BUILD_NUM="$(grep -E '^CURRENT_PROJECT_VERSION' Config/Shared.xcconfig | sed -E 's/.*= *//')"
[ -n "$VERSION" ] || die "could not read MARKETING_VERSION from Config/Shared.xcconfig"
log "Releasing $APP_NAME $VERSION (build $BUILD_NUM)"

# ── Re-run guard ─────────────────────────────────────────────────────────
# A rebuild is never byte-identical (timestamps, notarization ticket), so the
# DMG's sha256, Sparkle signature and size all change — and the `rm -rf` below
# deletes the original, leaving nothing to compare against. Anything already
# derived from the first build (docs/appcast.xml, the Homebrew cask, a
# published release asset) then points at a file that no longer exists.
# The item file is written only after staple validation, so it marks a run
# that finished; a run that died earlier leaves no marker and retries freely.
DONE_MARKER="$APPCAST_DIR/item-$VERSION.xml"
if [ -e "$DONE_MARKER" ]; then
  [ "${FORCE:-0}" = "1" ] || die "$APP_NAME $VERSION was already built successfully:
     $DONE_MARKER
     $APPCAST_DIR/$APP_NAME-$VERSION.dmg

  Still publishing $VERSION? You do not need this script again — use the DMG
  and item file above.

  Genuinely need a fresh build?  FORCE=1 Tools/release.sh
  Then re-derive EVERY digest from the new DMG: the cask's sha256, and the
  enclosure's edSignature + length from the new item-$VERSION.xml. If the old
  DMG is already a published release asset, replace that asset too."
  printf "\033[1;33m⚠ FORCE=1 — rebuilding %s. Every digest derived from the previous build is now stale.\033[0m\n" "$VERSION"
fi

# ── Preflight ────────────────────────────────────────────────────────────
security find-identity -v -p codesigning | grep -q "Developer ID Application" \
  || die "no Developer ID Application identity in keychain (setup step 1)"
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
  || die "notary profile '$NOTARY_PROFILE' not found (setup step 2)"
[ -n "$SPARKLE_PUBLIC_KEY" ] \
  || die "SPARKLE_PUBLIC_KEY unset (setup step 3) — without it the build ships no Sparkle public key and updates can't be verified. Get it from: \$SPARKLE_BIN/generate_keys -p"

if [ -z "$SPARKLE_BIN" ]; then
  SPARKLE_BIN="$(find ~/Library/Developer/Xcode/DerivedData -type d -path '*/artifacts/sparkle/Sparkle/bin' 2>/dev/null | head -1)"
fi
[ -x "$SPARKLE_BIN/sign_update" ] || die "Sparkle sign_update not found — set SPARKLE_BIN to <sparkle>/bin"

rm -rf "$BUILD_DIR" "$APPCAST_DIR"
mkdir -p "$BUILD_DIR" "$APPCAST_DIR"

# ── 1. Archive (Release) ─────────────────────────────────────────────────
log "Archiving…"
xcodebuild archive \
  -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$BUILD_DIR/$APP_NAME.xcarchive" \
  CODE_SIGN_IDENTITY="$DEVELOPER_ID" \
  CODE_SIGN_STYLE=Manual \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime" \
  >/dev/null

# ── 2. Export the signed .app ────────────────────────────────────────────
log "Exporting (Developer ID)…"
cat > "$BUILD_DIR/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
</dict></plist>
PLIST
xcodebuild -exportArchive \
  -archivePath "$BUILD_DIR/$APP_NAME.xcarchive" \
  -exportOptionsPlist "$BUILD_DIR/ExportOptions.plist" \
  -exportPath "$BUILD_DIR/export" >/dev/null
APP="$BUILD_DIR/export/$APP_NAME.app"
[ -d "$APP" ] || die "export produced no $APP_NAME.app"
codesign --verify --deep --strict "$APP" || die "codesign verify failed"

# ── 2b. Inject Sparkle Info.plist keys + re-sign ─────────────────────────
# GENERATE_INFOPLIST_FILE only emits Apple-known keys, so the custom Sparkle
# keys (SUFeedURL / SUPublicEDKey / SUEnableAutomaticChecks) never make it
# into the built app. Add them with PlistBuddy, then re-seal the bundle (a
# top-level Info.plist edit invalidates only the outer signature; nested code
# keeps its export-time signatures).
log "Injecting Sparkle keys + re-signing…"
PLIST="$APP/Contents/Info.plist"
SUFEED_URL="https://momoraul.github.io/Lupen/appcast.xml"
pb() { /usr/libexec/PlistBuddy -c "$1" "$PLIST" >/dev/null 2>&1; }
pb "Add :SUFeedURL string $SUFEED_URL"            || pb "Set :SUFeedURL $SUFEED_URL"
pb "Add :SUPublicEDKey string $SPARKLE_PUBLIC_KEY" || pb "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY"
pb "Add :SUEnableAutomaticChecks bool true"        || pb "Set :SUEnableAutomaticChecks true"
pb "Add :SUEnableInstallerLauncherService bool false" || pb "Set :SUEnableInstallerLauncherService false"
codesign --force --sign "$DEVELOPER_ID" --options runtime --timestamp "$APP"
codesign --verify --strict "$APP" || die "re-sign verify failed"
/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$PLIST" >/dev/null 2>&1 \
  || die "SUFeedURL injection failed"

# ── 3. DMG (with /Applications drop target) ──────────────────────────────
log "Building DMG…"
DMG="$APPCAST_DIR/$APP_NAME-$VERSION.dmg"
STAGE="$BUILD_DIR/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" \
  -ov -format UDZO "$DMG" >/dev/null
codesign --sign "$DEVELOPER_ID" --timestamp "$DMG"

# ── 4. Notarize + staple ─────────────────────────────────────────────────
log "Notarizing (this can take a few minutes)…"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG" || die "staple validation failed"

# ── 5. Sparkle signature + appcast item ──────────────────────────────────
log "Signing for Sparkle + updating appcast…"
# sign_update already emits BOTH sparkle:edSignature="…" AND length="…".
SIG_LINE="$("$SPARKLE_BIN/sign_update" "$DMG")"
PUBDATE="$(LC_ALL=en_US.UTF-8 date -u '+%a, %d %b %Y %H:%M:%S +0000')"
ITEM="    <item>
      <title>$VERSION</title>
      <pubDate>$PUBDATE</pubDate>
      <sparkle:version>$BUILD_NUM</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url=\"$APPCAST_BASE_URL/$(basename "$DMG")\" type=\"application/octet-stream\" $SIG_LINE />
    </item>"
echo "$ITEM" > "$APPCAST_DIR/item-$VERSION.xml"

cat <<DONE

✅ Built, signed, notarized, stapled:
   DMG  : $DMG
   item : $APPCAST_DIR/item-$VERSION.xml   (paste into appcast.xml's <channel>)

Next — do NOT run this script again for $VERSION: a rebuild changes the DMG's
sha256, Sparkle signature and size, invalidating anything already published.

  1. Create the GitHub Release and upload the DMG FIRST, so the digests you
     commit next describe a file that is already published:
       GH_HOST=github.com gh release create v$VERSION "$DMG" --title "$APP_NAME v$VERSION" \\
         --target "\$(git rev-parse origin/main)" --notes "<changelog summary>"
     (--target takes a branch name or the FULL 40-char SHA; an abbreviated
      SHA fails with HTTP 422.)

  2. Cross-check before committing anything — the uploaded digest and size
     must equal the local ones. If they differ, this script ran twice:
       GH_HOST=github.com gh release view v$VERSION --json assets --jq '.assets[]|{name,size,digest}'
       shasum -a 256 "$DMG"
       grep -o 'length="[0-9]*"' "$APPCAST_DIR/item-$VERSION.xml"

  3. Only then: paste item-$VERSION.xml into docs/appcast.xml (newest first),
     bump the Homebrew cask's version + sha256, commit, push.
DONE
