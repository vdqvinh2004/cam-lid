#!/bin/sh
# Builds the closed-lid helper, embeds it and the camlid link in the app bundle, and signs app and helper with distinct
# identifiers. Hardened runtime is required: the helper identity check rejects a signature without it.
# Signing is ad hoc by default, and then the installer pins each exact CDHash, so any rebuild needs a new install.
# With CAMLID_SIGN_IDENTITY set (a keychain identity name or SHA-1, see scripts/make-signing-identity.sh) all three
# are signed with that one certificate, the installer pins the certificate, and an app update keeps working until
# the helper itself changes (PowerHelperVersion).
set -eu
SIGN="${CAMLID_SIGN_IDENTITY:--}"
# CAMLID_SIGN_KEYCHAIN names a keychain outside the search list (a CI keychain); by default the search list is used.
sign() {
  if [ -n "${CAMLID_SIGN_KEYCHAIN:-}" ]; then codesign --force --sign "$SIGN" --keychain "$CAMLID_SIGN_KEYCHAIN" "$@"
  else codesign --force --sign "$SIGN" "$@"; fi
}
# Only a Debug build needs the library-validation exception (Xcode's debug dylib carries another ad-hoc signature);
# a Release app has no nested code, so it is signed with no entitlements at all.
seal_app() {
  if [ "${CONFIGURATION:-Debug}" = "Debug" ]; then
    sign --options runtime --entitlements "${SRCROOT}/Config/CamLid.dev-signing.entitlements" \
      --identifier com.camlid.CamLid "$1"
  else
    sign --options runtime --identifier com.camlid.CamLid "$1"
  fi
}
# `--seal-app <app>`: sign the app again, nothing else. Xcode writes the Shortcuts actions metadata (spec 039) into the
# bundle after every build phase, which breaks the seal made below, so release.sh seals the finished app once more.
if [ "${1:-}" = "--seal-app" ]; then seal_app "$2"; exit 0; fi
APP="${TARGET_BUILD_DIR}/${FULL_PRODUCT_NAME}"
SCRATCH="${DERIVED_FILE_DIR}/helper-build"
CONFIG=release
[ "${CONFIGURATION:-Debug}" = "Debug" ] && CONFIG=debug
# Release binaries must not carry this Mac's checkout path (#filePath, debug info): map it to "." in those builds, and the
# temporary build folder (CAMLID_BUILD_ROOT, set by release.sh) to /build, so the code hashes match between builds.
build_swift() {
  pkg="$1"; shift
  if [ "$CONFIG" = release ]; then
    env -u SDKROOT -u MACOSX_DEPLOYMENT_TARGET swift build -c "$CONFIG" --package-path "$pkg" "$@" \
      -Xswiftc -file-prefix-map -Xswiftc "$SRCROOT=." -Xswiftc -debug-prefix-map -Xswiftc "$SRCROOT=." \
      -Xcc -ffile-prefix-map="$SRCROOT=." -Xcc -fdebug-prefix-map="$SRCROOT=." \
      ${CAMLID_BUILD_ROOT:+-Xswiftc -file-prefix-map -Xswiftc "$CAMLID_BUILD_ROOT=/build" -Xswiftc -debug-prefix-map -Xswiftc "$CAMLID_BUILD_ROOT=/build" -Xlinker -oso_prefix -Xlinker "$CAMLID_BUILD_ROOT" -Xlinker -S -Xlinker -x}
  else
    env -u SDKROOT -u MACOSX_DEPLOYMENT_TARGET swift build -c "$CONFIG" --package-path "$pkg" "$@"
  fi
}
build_swift "${SRCROOT}/Packages/CamLidPowerHelper" --product camlid-power-helper --scratch-path "$SCRATCH"
DEST="${APP}/Contents/Library/LaunchServices"
mkdir -p "$DEST"
cp "$SCRATCH/$CONFIG/camlid-power-helper" "$DEST/camlid-power-helper"
sign --options runtime --identifier com.camlid.power-helper "$DEST/camlid-power-helper"
# The command-line tool ships inside the app as a link to the app's own executable, which runs as the command when started
# under the name `camlid` (CommandLineDispatch). The link is sealed by the app's signature. Not in Contents/MacOS: the
# filesystem is case-insensitive, so `camlid` there would be the app's own `CamLid` executable.
mkdir -p "${APP}/Contents/Helpers"
rm -f "${APP}/Contents/Helpers/camlid"
ln -s ../MacOS/CamLid "${APP}/Contents/Helpers/camlid"
# The agent skill ships inside the app, so the Settings button also works for a downloaded build (spec 022).
mkdir -p "${APP}/Contents/Resources"
cp "${SRCROOT}/.agents/skills/camlid/SKILL.md" "${APP}/Contents/Resources/SKILL.md"
seal_app "$APP"
