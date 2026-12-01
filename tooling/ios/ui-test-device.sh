#!/usr/bin/env bash
# Runs the PhoneRunner XCUITest suite on the connected iPhone.
#
# The PhoneRunner scheme builds only PhoneRunnerUITests, so xcodebuild installs the test runner
# (.xctrunner) and nothing else: the installed app com.zhangwei.dshgo.pawtest keeps its bundle id,
# its signing and its data. The suite launches that app by bundle id at runtime.
#
#   tooling/ios/ui-test-device.sh
#   ASC_KEY_PATH=AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_KEY_ISSUER=<uuid> tooling/ios/ui-test-device.sh
#
# Signing needs either an Apple ID added in Xcode > Settings > Accounts, or an App Store Connect
# API key (the ASC_KEY_* variables). Without one, xcodebuild cannot create the runner's
# development profile and fails with "No Accounts" / "No profiles for ...xctrunner".
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLUTTER="${FLUTTER:-flutter}"
TEAM="${DEVELOPMENT_TEAM:-G7SD32B8B5}"
DEVICE="${DEVICE_UDID:-00008140-00010D503647801C}"
# Xcode test installs a runner and can relaunch the user's app on a physical device.
python3 "$ROOT/tooling/paw_release_guard.py" guard --operation ios.device-test \
  --subject "PhoneRunner:$(git -C "$ROOT" rev-parse HEAD)" --target "$DEVICE"
DERIVED_DATA="${DERIVED_DATA:-$ROOT/app/ios/build/uitest-device}"
RESULT_BUNDLE="${RESULT_BUNDLE:-${TMPDIR:-/tmp}/paw-uitest-$(date +%Y%m%d-%H%M%S).xcresult}"

auth=()
if [ -n "${ASC_KEY_PATH:-}" ]; then
  : "${ASC_KEY_ID:?ASC_KEY_ID is required with ASC_KEY_PATH}"
  : "${ASC_KEY_ISSUER:?ASC_KEY_ISSUER is required with ASC_KEY_PATH}"
  auth+=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_KEY_ISSUER")
else
  # Without a key, Xcode's account must already be able to mint the runner profile.
  bash "$ROOT/tooling/ios/ui-test-signing.sh" || {
    echo
    echo "ui-test-device: signing is blocked, see the minimal actions above." >&2
    exit 2
  }
fi

if [ ! -f "$ROOT/app/ios/Flutter/Generated.xcconfig" ]; then
  (cd "$ROOT/app" && "$FLUTTER" pub get)
fi

exec xcodebuild test \
  -project "$ROOT/app/ios/Runner.xcodeproj" \
  -scheme PhoneRunner \
  -destination "id=$DEVICE" \
  -derivedDataPath "$DERIVED_DATA" \
  -resultBundlePath "$RESULT_BUNDLE" \
  "${auth[@]}" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  "$@"
