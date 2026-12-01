#!/usr/bin/env bash
# Read-only audit: can this Mac sign and run the PhoneRunner XCUITest bundle on the iPhone?
#
# Nothing here creates a profile, signs, installs or starts a test. It decodes the provisioning
# profiles already on disk, checks the device and team coverage, and says what is missing.
#
#   tooling/ios/ui-test-signing.sh
#
# Exit codes: 0 = a development profile covers the runner bundle id for this device,
#             2 = blocked, see the printed minimal actions.
set -uo pipefail

TEAM="${DEVELOPMENT_TEAM:-G7SD32B8B5}"
DEVICE="${DEVICE_UDID:-00008140-00010D503647801C}"
RUNNER_ID="${RUNNER_BUNDLE_ID:-com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner}"
PROFILE_DIR="${PROFILE_DIR:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
PLISTBUDDY=/usr/libexec/PlistBuddy

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "team    $TEAM"
echo "device  $DEVICE"
echo "runner  $RUNNER_ID"
echo "profiles $PROFILE_DIR"
echo

covered_profile=""
dev_identity=""
if security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
  dev_identity="$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" | head -1 | sed 's/^ *[0-9]*) //')"
fi

if [ -d "$PROFILE_DIR" ]; then
  shopt -s nullglob
  for file in "$PROFILE_DIR"/*.mobileprovision; do
    plist="$tmp/$(basename "${file%.mobileprovision}").plist"
    security cms -D -i "$file" -o "$plist" 2>/dev/null || continue
    name="$($PLISTBUDDY -c 'Print :Name' "$plist" 2>/dev/null)"
    uuid="$($PLISTBUDDY -c 'Print :UUID' "$plist" 2>/dev/null)"
    app_id="$($PLISTBUDDY -c 'Print :Entitlements:application-identifier' "$plist" 2>/dev/null)"
    profile_team="$($PLISTBUDDY -c 'Print :TeamIdentifier:0' "$plist" 2>/dev/null)"
    expiry="$($PLISTBUDDY -c 'Print :ExpirationDate' "$plist" 2>/dev/null | cut -c1-32)"
    task_allow="$($PLISTBUDDY -c 'Print :Entitlements:get-task-allow' "$plist" 2>/dev/null)"

    device_state="no"
    if $PLISTBUDDY -c 'Print :ProvisionedDevices' "$plist" >"$tmp/devices.txt" 2>/dev/null; then
      if grep -q "$DEVICE" "$tmp/devices.txt"; then device_state="yes"; fi
    else
      device_state="store"   # App Store profile: no device list, not runnable on hardware
    fi

    # Exact match, or a wildcard App ID such as TEAM.*
    case "$app_id" in
      "$RUNNER_ID"|"$TEAM.*") match="MATCH" ;;
      *) match="-" ;;
    esac
    if [ "$match" = "MATCH" ] && [ "$device_state" = "yes" ] && [ "$profile_team" = "$TEAM" ] && [ "$task_allow" = "true" ]; then
      covered_profile="$name ($uuid)"
    fi

    printf '%-58s  %s\n' "$name" "$uuid"
    printf '    app-id  %-52s team %s\n' "${app_id:-?}" "${profile_team:-?}"
    printf '    expires %-52s device %s  runner %s\n' "${expiry:-?}" "$device_state" "$match"
  done
else
  echo "no provisioning profile directory at $PROFILE_DIR"
fi

echo
echo "codesigning identity: ${dev_identity:-MISSING Apple Development identity}"
echo

status=0
if [ -z "$dev_identity" ]; then
  echo "BLOCKED: no Apple Development identity in the keychain."
  status=2
fi
if [ -z "$covered_profile" ]; then
  echo "BLOCKED: no iOS App Development profile covers $RUNNER_ID with device $DEVICE."
  status=2
else
  echo "OK: $covered_profile"
fi

if [ "$status" -ne 0 ]; then
  cat <<'EOF'

Minimal actions (the phone stays untouched; nothing here installs or re-signs the app):

 A. Sign the Apple ID into Xcode once (team Wei Zhang, G7SD32B8B5):
    Xcode > Settings > Accounts > "+" > Apple ID. Xcode then creates and reuses
    "iOS Team Provisioning Profile: <runner id>" automatically on the next build.
    Only the UI-test runner bundle gets a new App ID/profile; the app's own profile is unchanged.

 B. Use an App Store Connect API key instead of a signed-in account (works headless):
    App Store Connect > Users and Access > Integrations > App Store Connect API > Team Keys,
    create a key, download the .p8 once, note Key ID and Issuer ID, then:
      ASC_KEY_PATH=/path/AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_KEY_ISSUER=<issuer-uuid> \
        tooling/ios/ui-test-device.sh

 C. Manual portal: register App ID com.zhangwei.dshgo.pawtest.PhoneRunner.xctrunner (explicit,
    no capabilities needed for UI testing), then create an iOS App Development profile with
    certificate "Apple Development: Wei Zhang (8HH9R6CQ5J)" and device 00008140-00010D503647801C,
    download it and double-click to install. Still needs portal sign-in and two-factor.

Do not: change the app bundle id, re-sign the installed app, or move to a free personal team.
EOF
fi
exit "$status"
