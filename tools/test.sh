#!/bin/zsh
# Every test of the window, each group in a process of its own, so that they take one minute instead of seven.
# With a folder after it, the logs stay there. BELLBOARD_PICTURES=<folder> keeps the pictures too.
set -uo pipefail
cd "${0:A:h}/../app"
swift build --build-tests --jobs "${JOBS:-4}" || exit 1
products=$(swift build --show-bin-path)
developer=$(xcode-select -p)
helper=$(dirname "$(dirname "$(xcrun --find swift)")")/libexec/swift/pm/swiftpm-testing-helper
export DYLD_FRAMEWORK_PATH=$developer/Platforms/MacOSX.platform/Developer/Library/Frameworks
export DYLD_LIBRARY_PATH=$developer/Platforms/MacOSX.platform/Developer/usr/lib
logs=${1:-$(mktemp -d)}
mkdir -p "$logs"
group() {
  local name=$1 tests="$products/$2.xctest/Contents/MacOS/$2"
  "$helper" --test-bundle-path "$tests" "$tests" --testing-library swift-testing "${@:3}" > "$logs/$name.log" 2>&1
  echo $? > "$logs/$name.exit"
}
group grid BoardTests --filter PictureTests/grid &
group pictures BoardTests --filter PictureTests --skip PictureTests/grid &
group keyboard BoardTests --filter FieldTests &
group list BoardTests --filter ConversationTests &
group rest BoardTests --skip PictureTests --skip FieldTests --skip ConversationTests &
wait
# These measure time, so nothing else runs beside them.
group screen ScreenTests
group buddies BuddiesTests
bad=0
for name in grid pictures keyboard list rest screen buddies; do
  grep -hE "Test run with|recorded an issue" "$logs/$name.log"
  [[ $(<"$logs/$name.exit") == 0 ]] || { bad=1; echo "$name failed, see $logs/$name.log" >&2; }
done
exit $bad
