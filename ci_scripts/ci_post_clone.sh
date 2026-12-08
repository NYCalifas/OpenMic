#!/bin/sh
# Xcode Cloud runs this right after cloning. The Xcode project is generated from
# project.yml (it's gitignored), so install XcodeGen and generate it here.
set -eu
cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"

# Signing: Xcode Cloud signs with the team that owns the app. Set DEVELOPMENT_TEAM
# as a workflow environment variable (Xcode › Manage Workflows › Environment).
if [ -n "${DEVELOPMENT_TEAM:-}" ] && [ ! -f Config/Local.xcconfig ]; then
  printf 'DEVELOPMENT_TEAM = %s\n' "$DEVELOPMENT_TEAM" > Config/Local.xcconfig
fi

# Build number = UTC timestamp, the same scheme as `make testflight`, so builds from
# the Mac and from Xcode Cloud always increase and never collide.
BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
sed -i '' -E "s/(CURRENT_PROJECT_VERSION: )\"[0-9]+\"/\1\"${BUILD_NUMBER}\"/" project.yml
echo "Build number ${BUILD_NUMBER}"

brew install xcodegen
xcodegen generate
