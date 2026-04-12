#!/usr/bin/env bash
# ios-deploy.sh - Build, test, and distribute a Capacitor iOS app.
# Run this AFTER bootstrap-ios.sh has set up the Capacitor project.
#
# What it does:
#   1. Sets your Apple Team ID for code signing
#   2. Builds for simulator, device, or archive
#   3. Guides you through TestFlight upload
#
# Usage:
#   bash ios-deploy.sh                    # interactive — walks you through everything
#   bash ios-deploy.sh --team ABC123      # just set Team ID
#   bash ios-deploy.sh --simulator        # quick simulator build
#   bash ios-deploy.sh --device           # build + install on physical device
#   bash ios-deploy.sh --archive          # archive for TestFlight
#
# Environment variables (for non-interactive use):
#   APPLE_TEAM_ID=ABC123DEFG

set -euo pipefail

say()  { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[!]\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m[x]\033[0m %s\n" "$*" >&2; exit 1; }
ok()   { printf "\033[1;32m ✓\033[0m %s\n" "$*"; }
ask()  { local ans; read -rp $'\033[1;34m==>\033[0m '"$1"' ' ans; echo "$ans"; }

# --- preflight ---------------------------------------------------------------
[[ -d ios/App/App.xcodeproj ]] || die "No ios/ project found. Run bootstrap-ios.sh first."
command -v xcodebuild >/dev/null || die "Xcode is required. Install from the Mac App Store."
command -v sips >/dev/null || die "sips not found (should ship with macOS)."

XCODEPROJ="ios/App/App.xcodeproj"
PBXPROJ="$XCODEPROJ/project.pbxproj"

# Parse CLI flags
FLAG_ICON=""
FLAG_TEAM=""
FLAG_ARCHIVE=""
FLAG_SIMULATOR=""
FLAG_DEVICE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --team)     FLAG_TEAM="$2"; shift 2 ;;
    --archive)  FLAG_ARCHIVE=1; shift ;;
    --simulator) FLAG_SIMULATOR=1; shift ;;
    --device)   FLAG_DEVICE=1; shift ;;
    -h|--help)
      echo "Usage: ios-deploy.sh [--team TEAM_ID] [--archive|--simulator|--device]"
      exit 0 ;;
    *) die "Unknown flag: $1" ;;
  esac
done

# =============================================================================
# STEP 1: Apple Team ID + Code Signing
# =============================================================================

set_team_id() {
  local team_id="$1"

  # Validate format: 10 alphanumeric characters
  [[ "$team_id" =~ ^[A-Z0-9]{10}$ ]] || die "Invalid Team ID format: $team_id (expected 10 alphanumeric chars, e.g. ABC123DEFG)"

  # Check if DEVELOPMENT_TEAM is already set in the project
  if grep -q "DEVELOPMENT_TEAM = $team_id;" "$PBXPROJ"; then
    ok "Team ID already set to $team_id"
    return
  fi

  say "Setting DEVELOPMENT_TEAM = $team_id in Xcode project"

  # Replace existing DEVELOPMENT_TEAM or add it to all build config sections
  if grep -q "DEVELOPMENT_TEAM" "$PBXPROJ"; then
    # Replace existing value
    sed -i '' "s/DEVELOPMENT_TEAM = [^;]*/DEVELOPMENT_TEAM = $team_id/g" "$PBXPROJ"
  else
    # Add DEVELOPMENT_TEAM after each CODE_SIGN_STYLE line
    sed -i '' "/CODE_SIGN_STYLE/a\\
\\				DEVELOPMENT_TEAM = $team_id;" "$PBXPROJ"
  fi

  ok "Team ID set to $team_id"
}

# Determine Team ID
TEAM_ID="${FLAG_TEAM:-${APPLE_TEAM_ID:-}}"
current_team=$(grep "DEVELOPMENT_TEAM" "$PBXPROJ" 2>/dev/null | head -1 | sed 's/.*= //;s/;.*//' | tr -d '[:space:]' || true)

if [[ -z "$TEAM_ID" ]]; then
  if [[ -n "$current_team" && "$current_team" != '""' && "$current_team" != "" ]]; then
    say "Current Team ID: $current_team"
    new_team=$(ask "Press Enter to keep, or type a new Team ID:")
    if [[ -n "$new_team" ]]; then
      TEAM_ID="$new_team"
    fi
  else
    say "No Apple Team ID set. You need this for device builds and distribution."
    echo ""
    echo "  Find your Team ID at: https://developer.apple.com/account"
    echo "  → Membership Details → Team ID"
    echo ""
    echo "  Free accounts work for personal device testing (7-day certs)."
    echo "  Paid accounts (\$99/yr) are needed for TestFlight and App Store."
    echo ""
    TEAM_ID=$(ask "Apple Team ID (10 chars, e.g. ABC123DEFG, or Enter to skip):")
  fi
fi

if [[ -n "$TEAM_ID" ]]; then
  set_team_id "$TEAM_ID"
fi

# =============================================================================
# STEP 3: Build
# =============================================================================

# Determine build mode
BUILD_MODE=""
if [[ -n "$FLAG_ARCHIVE" ]]; then
  BUILD_MODE="archive"
elif [[ -n "$FLAG_DEVICE" ]]; then
  BUILD_MODE="device"
elif [[ -n "$FLAG_SIMULATOR" ]]; then
  BUILD_MODE="simulator"
fi

if [[ -z "$BUILD_MODE" ]]; then
  echo ""
  say "What would you like to build?"
  echo "  1) Simulator (no signing required)"
  echo "  2) Device (requires Team ID)"
  echo "  3) Archive for TestFlight (requires paid Team ID)"
  echo "  4) Skip build"
  echo ""
  choice=$(ask "Choice [1-4]:")
  case "$choice" in
    1) BUILD_MODE="simulator" ;;
    2) BUILD_MODE="device" ;;
    3) BUILD_MODE="archive" ;;
    *) BUILD_MODE="" ;;
  esac
fi

# Sync web assets before building
if [[ -n "$BUILD_MODE" ]]; then
  say "Syncing web assets..."
  pnpm build && npx cap sync ios
fi

case "$BUILD_MODE" in
  simulator)
    say "Building for iOS Simulator..."
    cd ios/App
    xcodebuild \
      -project App.xcodeproj \
      -target App \
      -configuration Debug \
      -sdk iphonesimulator \
      -arch arm64 \
      build \
      CODE_SIGNING_ALLOWED=NO \
      2>&1 | tail -5
    cd ../..

    ok "Simulator build succeeded!"
    echo ""
    say "To run on the simulator:"
    echo "  xcrun simctl boot \"iPhone 17\"    # or any available sim"
    echo "  open -a Simulator"
    echo "  xcrun simctl install booted ios/App/build/Debug-iphonesimulator/App.app"
    APP_ID_FROM_CONFIG=$(grep -o 'appId: "[^"]*"' capacitor.config.ts 2>/dev/null | cut -d'"' -f2 || echo "YOUR_APP_ID")
    echo "  xcrun simctl launch booted $APP_ID_FROM_CONFIG"
    ;;

  device)
    [[ -n "$TEAM_ID" || -n "$current_team" ]] || die "Team ID required for device builds. Re-run with --team YOUR_TEAM_ID"

    say "Building for device..."
    echo ""
    echo "  Plug in your iPhone via USB/USB-C."
    echo "  If this is your first time:"
    echo "    1. Trust this computer on your iPhone when prompted"
    echo "    2. After build, go to iPhone → Settings → General"
    echo "       → VPN & Device Management → trust your developer cert"
    echo ""

    # Find connected device
    DEVICE_ID=$(xcrun xctrace list devices 2>/dev/null | grep -E "iPhone|iPad" | grep -v "Simulator" | head -1 | grep -oE '[A-F0-9-]{36}' || true)

    if [[ -z "$DEVICE_ID" ]]; then
      warn "No physical iOS device detected."
      say "Connect your iPhone and try again, or use Xcode:"
      echo "  open ios/App/App.xcodeproj"
      echo "  Select your device → Cmd+R"
    else
      ok "Found device: $DEVICE_ID"
      say "Building and installing..."
      cd ios/App
      xcodebuild \
        -project App.xcodeproj \
        -scheme App \
        -configuration Debug \
        -destination "id=$DEVICE_ID" \
        build \
        2>&1 | tail -10
      cd ../..
      ok "Build succeeded! Check your device."
    fi
    ;;

  archive)
    [[ -n "$TEAM_ID" || -n "$current_team" ]] || die "Team ID required for archive. Re-run with --team YOUR_TEAM_ID"

    ARCHIVE_PATH="build/App.xcarchive"
    say "Creating release archive..."
    cd ios/App
    xcodebuild \
      -project App.xcodeproj \
      -scheme App \
      -configuration Release \
      -archivePath "../../$ARCHIVE_PATH" \
      archive \
      2>&1 | tail -10
    cd ../..

    if [[ -d "$ARCHIVE_PATH" ]]; then
      ok "Archive created at $ARCHIVE_PATH"
      echo ""
      say "To upload to TestFlight:"
      echo ""
      echo "  Option A — Xcode GUI (recommended for first time):"
      echo "    1. Open Xcode"
      echo "    2. Window → Organizer (or Cmd+Shift+O on the archive)"
      echo "    3. Select your archive → Distribute App"
      echo "    4. Choose 'App Store Connect' → Upload"
      echo "    5. Wait for processing email (~10-30 min)"
      echo "    6. In App Store Connect → TestFlight → add yourself as tester"
      echo ""
      echo "  Option B — CLI (needs App Store Connect API key):"
      echo "    xcrun altool --upload-app \\"
      echo "      --type ios \\"
      echo "      --file \"$ARCHIVE_PATH\" \\"
      echo "      --apiKey YOUR_KEY_ID \\"
      echo "      --apiIssuer YOUR_ISSUER_ID"
      echo ""
      echo "  Generate an API key at:"
      echo "    https://appstoreconnect.apple.com/access/integrations/api"
      echo ""

      # Check if app record exists
      echo ""
      say "Before uploading, make sure you have:"
      echo "  1. Registered your Bundle ID at https://developer.apple.com/account/resources/identifiers"
      echo "  2. Created an app record in App Store Connect:"
      echo "     https://appstoreconnect.apple.com/apps"
      echo "     (New App → iOS → select your Bundle ID)"
      echo ""
      warn "The Bundle ID in App Store Connect must exactly match your capacitor.config.ts appId."
      APP_ID_FROM_CONFIG=$(grep -o 'appId: "[^"]*"' capacitor.config.ts 2>/dev/null | cut -d'"' -f2 || echo "YOUR_APP_ID")
      echo "  Your current appId: $APP_ID_FROM_CONFIG"
    else
      die "Archive failed. Check the xcodebuild output above."
    fi
    ;;

  "")
    say "Skipping build."
    ;;
esac

echo ""
say "Done!"
