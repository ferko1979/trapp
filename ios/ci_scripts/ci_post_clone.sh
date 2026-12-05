#!/bin/sh
# Xcode Cloud: runs after the clone, before the build. Needs these workflow secrets
# (App Store Connect → Xcode Cloud → workflow → Environment, mark as "Secret"):
#   GOOGLE_SERVICE_INFO_PLIST_B64  – base64 of GoogleService-Info.plist (base64 -i GoogleService-Info.plist)
set -eu
cd "$CI_PRIMARY_REPOSITORY_PATH/ios"

if [ -n "${GOOGLE_SERVICE_INFO_PLIST_B64:-}" ]; then
  echo "$GOOGLE_SERVICE_INFO_PLIST_B64" | base64 --decode > TrApp/Config/GoogleService-Info.plist
  REVERSED=$(/usr/libexec/PlistBuddy -c "Print :REVERSED_CLIENT_ID" TrApp/Config/GoogleService-Info.plist)
  echo "GOOGLE_REVERSED_CLIENT_ID = $REVERSED" > TrApp/Config/Local.xcconfig
else
  echo "warning: GOOGLE_SERVICE_INFO_PLIST_B64 not set — the app will build but Firebase will not start" >&2
fi

# Keep the committed TrApp.xcodeproj in sync with project.yml.
if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi
xcodegen generate
