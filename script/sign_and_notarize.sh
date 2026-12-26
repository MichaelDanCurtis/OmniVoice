#!/usr/bin/env bash
#
# Sign OmniCadence.app with a Developer ID Application certificate under the
# hardened runtime, then notarize and staple it (and the DMG) for distribution
# outside the Mac App Store.
#
# OmniCadence cannot ship on the Mac App Store: its core (Accessibility text
# insertion into other apps, global push-to-talk hotkeys, and spawned local
# engine binaries such as omnivoice-engine or optional bundled Python) is
# incompatible with the App Sandbox. Developer ID + notarization is the
# correct distribution path.
#
# One-time prerequisites (only the account holder can do these):
#
#   1. Create a "Developer ID Application" certificate in your login keychain:
#        Xcode > Settings > Accounts > (your team) > Manage Certificates >
#        "+" > Developer ID Application
#      Verify:
#        security find-identity -v -p codesigning ~/Library/Keychains/login.keychain-db \
#          | grep "Developer ID Application"
#
#   2. Store notarization credentials as a notarytool keychain profile
#      (using an app-specific password from appleid.apple.com, or an
#      App Store Connect API key):
#        xcrun notarytool store-credentials omnivoice-notary \
#          --apple-id "michaeldancurtis@gmail.com" \
#          --team-id P7R2A675CN \
#          --password "<app-specific-password>"
#
# Usage:
#   script/sign_and_notarize.sh [path/to/OmniCadence.app] [path/to/OmniCadence.dmg]
#
# Env overrides:
#   OMNIVOICE_SIGN_IDENTITY   full identity string (default: auto-detected)
#   OMNIVOICE_NOTARY_PROFILE  notarytool keychain profile (default: omnivoice-notary)
#   OMNIVOICE_TEAM_ID         Apple Team ID (default: P7R2A675CN)
#   OMNIVOICE_SKIP_NOTARIZE   set to 1 to sign + verify only (no upload)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-$ROOT_DIR/dist/OmniCadence.app}"
DMG="${2:-$ROOT_DIR/dist/OmniCadence.dmg}"
ENTITLEMENTS="$ROOT_DIR/script/OmniCadence.entitlements"
BUNDLE_ID="com.omnicadence.app"
TEAM_ID="${OMNIVOICE_TEAM_ID:-P7R2A675CN}"
NOTARY_PROFILE="${OMNIVOICE_NOTARY_PROFILE:-omnivoice-notary}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[[ -d "$APP" ]] || fail "app bundle not found: $APP (build it first, e.g. ./script/build_and_run.sh --dmg)"
[[ -f "$ENTITLEMENTS" ]] || fail "entitlements not found: $ENTITLEMENTS"

# --- Resolve the Developer ID Application identity -------------------------
# Search the login keychain directly so a corrupted user search list (which
# build_and_run.sh has historically produced) can't hide the certificate.
IDENTITY="${OMNIVOICE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null \
    | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi
[[ -n "$IDENTITY" ]] || fail "No 'Developer ID Application' identity in $LOGIN_KEYCHAIN.
Create one: Xcode > Settings > Accounts > Manage Certificates > + Developer ID Application."
log "Signing identity: $IDENTITY"

# --- 1. Sparkle.framework: sign nested helpers as bundles, inside-out ------
# (XPC services + Updater.app + Autoupdate, then the framework). Done before and
# excluded from the generic sweep so re-signing inner Mach-O can't break seals.
SPARKLE_FW="$APP/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE_FW" ]]; then
  log "Signing Sparkle.framework helpers..."
  for helper in \
    "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc" \
    "$SPARKLE_FW/Versions/B/XPCServices/Installer.xpc" \
    "$SPARKLE_FW/Versions/B/Updater.app" \
    "$SPARKLE_FW/Versions/B/Autoupdate"; do
    [[ -e "$helper" ]] && codesign --force --options runtime --timestamp --sign "$IDENTITY" "$helper"
  done
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$SPARKLE_FW"
fi

# --- 2. Sign every other nested Mach-O, inside-out -------------------------
log "Signing nested libraries (.dylib/.so)..."
while IFS= read -r lib; do
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib"
done < <(find "$APP/Contents" -type f \( -name "*.dylib" -o -name "*.so" \) ! -path "*/Sparkle.framework/*" | sort -r)

log "Signing nested executables (e.g. omnivoice-engine, llama-server, bundled python) with entitlements..."
while IFS= read -r exe; do
  case "$exe" in "$APP/Contents/MacOS/"*) continue ;; esac   # main exe signed via bundle
  case "$exe" in *"/Sparkle.framework/"*) continue ;; esac   # handled in step 1
  if file "$exe" 2>/dev/null | grep -q "Mach-O"; then
    codesign --force --options runtime --timestamp \
      --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$exe"
  fi
done < <(find "$APP/Contents" -type f -perm +111 ! -name "*.dylib" ! -name "*.so" ! -path "*/Sparkle.framework/*")

# --- 3. Sign the app bundle (main executable) ------------------------------
log "Signing app bundle..."
codesign --force --options runtime --timestamp \
  --entitlements "$ENTITLEMENTS" \
  --identifier "$BUNDLE_ID" \
  --sign "$IDENTITY" "$APP"

# --- 4. Verify -------------------------------------------------------------
log "Verifying signature..."
codesign --verify --strict --deep --verbose=2 "$APP"
log "Pre-notarization Gatekeeper check (expect 'rejected' until notarized):"
spctl -a -vvv -t exec "$APP" 2>&1 || true

if [[ "${OMNIVOICE_SKIP_NOTARIZE:-0}" == "1" ]]; then
  log "OMNIVOICE_SKIP_NOTARIZE=1 — signed only, skipping notarization."
  exit 0
fi

# --- 5. Notarize + staple --------------------------------------------------
notarize() {
  local artifact="$1"
  log "Submitting $(basename "$artifact") to Apple notary service (a few minutes)..."
  xcrun notarytool submit "$artifact" --keychain-profile "$NOTARY_PROFILE" --wait
}

# Notarize the app (via zip), then staple the .app itself.
APP_ZIP="$(dirname "$APP")/$(basename "$APP" .app)-notarize.zip"
/usr/bin/ditto -c -k --keepParent "$APP" "$APP_ZIP"
notarize "$APP_ZIP"
log "Stapling app..."
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
rm -f "$APP_ZIP"

# Build the DMG *from the now-stapled app* (correct order), then sign +
# notarize + staple the DMG itself.
log "Building DMG from the notarized app..."
DMG_STAGE_PARENT="$(mktemp -d)"
DMG_STAGE="$DMG_STAGE_PARENT/OmniCadence"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
mkdir -p "$(dirname "$DMG")"
rm -f "$DMG"
hdiutil create -volname "OmniCadence" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$DMG_STAGE_PARENT"

log "Signing DMG..."
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
log "Stapling DMG..."
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

# --- 6. Update the Sparkle appcast (the update feed) -----------------------
SIGN_UPDATE="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/sign_update"
APPCAST="$ROOT_DIR/dist/appcast.xml"
VERSION="${OMNIVOICE_APP_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo 3.0.0)}"
BUILD_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>/dev/null || echo "$VERSION")"
DOWNLOAD_BASE="${OMNIVOICE_DOWNLOAD_BASE:-https://github.com/MichaelDanCurtis/OmniCadence/releases/download/v$VERSION}"
if [[ -x "$SIGN_UPDATE" ]]; then
  log "EdDSA-signing the DMG and writing $APPCAST..."
  ED_ATTRS="$("$SIGN_UPDATE" "$DMG")"   # -> sparkle:edSignature="..." length="..."
  cat >"$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>OmniCadence</title>
    <item>
      <title>Version $VERSION</title>
      <sparkle:version>$BUILD_VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="$DOWNLOAD_BASE/OmniCadence.dmg" type="application/octet-stream" $ED_ATTRS />
    </item>
  </channel>
</rss>
XML
  log "Appcast written."
else
  log "sign_update not found ($SIGN_UPDATE) — skipping appcast. Build the package first."
fi

# --- 7. Publish to GitHub Releases (opt-in) --------------------------------
# SUFeedURL is https://github.com/.../releases/latest/download/appcast.xml, so the
# appcast must live on the newest release alongside OmniCadence.dmg. Set OMNIVOICE_PUBLISH=1
# to create/update the v$VERSION release and upload both assets in one shot.
if [[ "${OMNIVOICE_PUBLISH:-0}" == "1" ]]; then
  command -v gh >/dev/null || fail "OMNIVOICE_PUBLISH=1 but the GitHub CLI ('gh') is not installed."
  [[ -f "$APPCAST" ]] || fail "appcast was not generated ($APPCAST); cannot publish."
  TAG="v$VERSION"
  NOTES_FILE="${OMNIVOICE_RELEASE_NOTES:-$ROOT_DIR/docs/V3_RELEASE_NOTES.md}"
  if gh release view "$TAG" >/dev/null 2>&1; then
    log "Release $TAG exists — uploading DMG + appcast (clobbering existing assets)..."
    gh release upload "$TAG" "$DMG" "$APPCAST" --clobber
    gh release edit "$TAG" --latest
  else
    log "Creating GitHub release $TAG with DMG + appcast..."
    if [[ -f "$NOTES_FILE" ]]; then
      gh release create "$TAG" "$DMG" "$APPCAST" --title "OmniCadence $VERSION" --notes-file "$NOTES_FILE" --latest
    else
      gh release create "$TAG" "$DMG" "$APPCAST" --title "OmniCadence $VERSION" --generate-notes --latest
    fi
  fi
  log "Published $TAG. Sparkle clients will pick up the update from the feed."
else
  log "Set OMNIVOICE_PUBLISH=1 to auto-create the GitHub release, or upload BOTH"
  log "  $DMG and $APPCAST to the v$VERSION release manually."
fi

log "Done. Final Gatekeeper assessment:"
spctl -a -vvv -t exec "$APP" 2>&1 || true
log "Distribute: $DMG (notarized + stapled)."
