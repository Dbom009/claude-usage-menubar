#!/usr/bin/env bash
# Build ClaudeUsage.app. No Xcode project — swiftc plus a hand-written bundle.
#
#   ./build.sh          build only
#   ./build.sh --run    build, replace any running copy, launch
#   ./build.sh --demo   build and run with synthetic data (no network, no Keychain)
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="ClaudeUsage"
BUNDLE="build/${APP_NAME}.app"
MACOS_DIR="${BUNDLE}/Contents/MacOS"

rm -rf "$BUNDLE"
mkdir -p "$MACOS_DIR" "${BUNDLE}/Contents/Resources"

swiftc \
	-O \
	-target arm64-apple-macosx14.0 \
	-framework AppKit \
	-framework UserNotifications \
	-o "${MACOS_DIR}/${APP_NAME}" \
	Sources/*.swift

cp Info.plist "${BUNDLE}/Contents/Info.plist"

# Stamp what this build actually is, so the popover can say so. Written into
# the *bundle's* copy only — the source Info.plist keeps its placeholder, so
# building never dirties the working tree and then reports it as dirty.
#
# The commit is the half that matters: two builds share a marketing version, so
# only the SHA answers "am I running the thing I just built". A trailing `+`
# means the binary includes edits that are not committed, which is exactly what
# you need to know when a build "should" contain a fix.
PLIST="${BUNDLE}/Contents/Info.plist"
if git rev-parse --git-dir >/dev/null 2>&1; then
	COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
	# Only the paths that end up in the binary count as dirty; --porcelain also
	# catches untracked files, which a plain `git diff` would miss.
	if [ -n "$(git status --porcelain -- Sources Info.plist build.sh 2>/dev/null)" ]; then
		COMMIT="${COMMIT}+"
	fi
	# CFBundleVersion has to stay monotonic and numeric for LaunchServices, so
	# the SHA goes in its own key instead of overwriting it.
	COUNT=$(git rev-list --count HEAD 2>/dev/null || echo 1)
	plutil -replace CFBundleVersion -string "$COUNT" "$PLIST"
	plutil -replace GitCommit -string "$COMMIT" "$PLIST"
	VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")
	echo "Stamped: ${VERSION} (${COMMIT}), build ${COUNT}"
fi

# App icon. Regenerated only when the artwork is newer than the .icns — ten
# `sips` invocations is a second or so, and it has no business running on a
# build that only changed Swift.
ICON_SRC="Resources/AppIcon.png"
ICON_OUT="Resources/AppIcon.icns"
if [ -f "$ICON_SRC" ]; then
	if [ ! -f "$ICON_OUT" ] || [ "$ICON_SRC" -nt "$ICON_OUT" ]; then
		ICONSET=$(mktemp -d)/AppIcon.iconset
		mkdir -p "$ICONSET"
		# Every size macOS asks for. The @2x entries are the same pixel count as
		# the next size up, but Finder wants both names present.
		for spec in "16 16x16" "32 16x16@2x" "32 32x32" "64 32x32@2x" \
		            "128 128x128" "256 128x128@2x" "256 256x256" \
		            "512 256x256@2x" "512 512x512" "1024 512x512@2x"; do
			set -- $spec
			sips -z "$1" "$1" "$ICON_SRC" --out "${ICONSET}/icon_$2.png" >/dev/null 2>&1
		done
		iconutil -c icns "$ICONSET" -o "$ICON_OUT"
		rm -rf "$(dirname "$ICONSET")"
		echo "Rebuilt $ICON_OUT"
	fi
	cp "$ICON_OUT" "${BUNDLE}/Contents/Resources/AppIcon.icns"
fi

# Sign after the Info.plist is in place, so it gets bound and the resources sealed.
#
# This is what keeps the Keychain quiet. swiftc's linker emits an ad-hoc
# signature whose designated requirement is a bare cdhash — a hash of the
# binary — and Keychain ACL entries are keyed on that requirement. A rebuild
# changes the hash, the ACL entry stops matching, and "Always Allow" has to be
# clicked all over again. Signing with a real identity gives an identity-based
# requirement that is stable across rebuilds, so the grant is made once.
#
#   SIGN_IDENTITY="..."   pick a specific identity
#   SIGN_IDENTITY=-       force ad-hoc (re-prompts every build)
if [ -z "${SIGN_IDENTITY+set}" ]; then
	SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
		| awk -F'"' '/"/ {print $2; exit}')
fi

if [ -n "$SIGN_IDENTITY" ] && [ "$SIGN_IDENTITY" != "-" ]; then
	# --options runtime enables the hardened runtime, which turns on library
	# validation: only code signed by the same identity can be loaded into the
	# process. This process holds a live OAuth token in memory for the length of
	# a poll, so making it non-injectable is worth the one flag.
	codesign --force --sign "$SIGN_IDENTITY" \
		--identifier co.steinand.claudeusage \
		--options runtime \
		"$BUNDLE"
	echo "Signed: ${SIGN_IDENTITY} (hardened runtime)"
else
	codesign --force --sign - --identifier co.steinand.claudeusage "$BUNDLE"
	echo "Signed: ad-hoc — the Keychain will re-prompt after every build."
fi

touch "$BUNDLE"   # nudge LaunchServices into re-reading the bundle

echo "Built ${BUNDLE}"

# killall is asynchronous: without the wait, the new copy can spawn while the
# old one is still dying, and the new one's single-instance guard sees it and
# exits — leaving nothing running. Bounded so a wedged process can't hang us.
stop_running() {
	killall "$APP_NAME" 2>/dev/null || true
	for _ in $(seq 50); do
		pgrep -qx "$APP_NAME" || return 0
		sleep 0.1
	done
	echo "warning: an old $APP_NAME is still running" >&2
}

case "${1:-}" in
	--run)
		stop_running
		open "$BUNDLE"
		echo "Launched. Look at the right-hand side of the menu bar."
		;;
	--demo)
		stop_running
		CLAUDE_USAGE_DEMO=1 "${MACOS_DIR}/${APP_NAME}" &
		echo "Launched in demo mode (pid $!). Synthetic buckets: 24% / 41% / 92%."
		;;
esac
