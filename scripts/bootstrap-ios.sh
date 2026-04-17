#!/usr/bin/env bash
# bootstrap-ios.sh - Turn a Primitive app into an iOS app via Capacitor.
# Idempotent: safe to re-run. Detects existing state and skips completed steps.
#
# What it does:
#   0. Upgrades stale Primitive deps + fixes .env.production placeholder URLs
#   1. Installs Capacitor deps
#   2. Writes capacitor.config.ts
#   3. Builds web assets + scaffolds ios/ project
#   4. Prompts for app icon
#   5. Adds convenience scripts to package.json
#   6. Configures Primitive backend auth for mobile (OTP, CORS)
#   7. Guides you through PrimitiveLogin component changes (or run /ios-adapt)
#   8. Optionally tests on iOS Simulator
#
# Usage:
#   bash bootstrap-ios.sh                                     # interactive
#   APP_ID=com.foo.bar APP_NAME=Foo bash bootstrap-ios.sh     # non-interactive
#   APP_ID=com.foo.bar APP_NAME=Foo MOBILE_ONLY=1 bash bootstrap-ios.sh  # disable non-mobile auth

set -euo pipefail

say()  { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[!]\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m[x]\033[0m %s\n" "$*" >&2; exit 1; }
ask()  { local ans; read -rp $'\033[1;34m==>\033[0m '"$1"' [Y/n] ' ans; [[ -z "$ans" || "$ans" =~ ^[Yy] ]]; }

# --- preflight ---------------------------------------------------------------
[[ -f package.json ]] || die "Run this from the root of a Primitive app (no package.json found)."
command -v pnpm >/dev/null || die "pnpm is required."
command -v npx  >/dev/null || die "npx is required."

# Check primitive CLI is available and authenticated
if ! npx primitive-admin whoami --json >/dev/null 2>&1; then
  warn "Not logged in to Primitive CLI."
  say "Run: npx primitive-admin login"
  say "Then re-run this script."
  die "primitive-admin login required for auth configuration."
fi

MOBILE_ONLY="${MOBILE_ONLY:-}"

# --- prompts -----------------------------------------------------------------
APP_ID="${APP_ID:-}"
APP_NAME="${APP_NAME:-}"
if [[ -z "$APP_ID" ]]; then
  read -rp "Bundle ID (e.g. com.yourco.yourapp): " APP_ID
fi
if [[ -z "$APP_NAME" ]]; then
  read -rp "App display name: " APP_NAME
fi
[[ "$APP_ID" =~ ^[a-z0-9.-]+\.[a-z0-9.-]+$ ]] || die "Invalid appId: $APP_ID"

# =============================================================================
# PHASE A: Pre-flight fixes for fresh Primitive apps
# =============================================================================

# --- step 0a: upgrade Primitive deps -----------------------------------------
# The template ships stale js-bao/js-bao-wss-client versions that are
# incompatible (wss-client imports symbols that don't exist in the old js-bao).
say "Ensuring Primitive dependencies are up to date..."
pnpm update js-bao js-bao-wss-client primitive-app primitive-admin --latest 2>/dev/null || true

# --- step 0b: fix .env.production placeholder URLs ---------------------------
# The template ships .env.production with literal "[YOUR PRODUCTION URL]"
# placeholders. These crash the app at runtime when `new URL()` is called.
# For iOS development, we replace them with localhost until a real domain is set.
if [[ -f .env.production ]] && grep -q '\[YOUR PRODUCTION URL\]' .env.production; then
  say "Fixing placeholder URLs in .env.production"
  # Read the dev .env base URL to use as fallback
  DEV_BASE_URL=$(grep '^VITE_BASE_URL=' .env 2>/dev/null | cut -d= -f2 || echo "http://localhost:5173")
  DEV_OAUTH_URI=$(grep '^VITE_OAUTH_REDIRECT_URI=' .env 2>/dev/null | cut -d= -f2 || echo "http://localhost:5173/oauth/callback")
  sed -i '' "s|https://\[YOUR PRODUCTION URL\]/oauth/callback|${DEV_OAUTH_URI}|g" .env.production
  sed -i '' "s|https://\[YOUR PRODUCTION URL\]|${DEV_BASE_URL}|g" .env.production
  # Disable auth proxy since there's no production proxy deployed yet
  sed -i '' 's|VITE_ENABLE_AUTH_PROXY="true"|VITE_ENABLE_AUTH_PROXY="false"|g' .env.production
  warn "Replaced placeholder URLs in .env.production with dev values."
  warn "Update these when you deploy to a real domain."
fi

# =============================================================================
# PHASE B: Capacitor setup
# =============================================================================

# --- step 1: capacitor deps --------------------------------------------------
if [[ ! -d node_modules/@capacitor/core ]]; then
  say "Installing Capacitor dependencies"
  pnpm add @capacitor/core @capacitor/ios @capacitor/app @capacitor/splash-screen
  pnpm add -D @capacitor/cli
else
  say "Capacitor deps already present - skipping"
fi

# --- step 2: capacitor.config.ts ---------------------------------------------
if [[ ! -f capacitor.config.ts ]]; then
  say "Writing capacitor.config.ts"
  cat > capacitor.config.ts <<EOF
import type { CapacitorConfig } from "@capacitor/cli";

const config: CapacitorConfig = {
  appId: "${APP_ID}",
  appName: "${APP_NAME}",
  webDir: "dist",
  plugins: {
    SplashScreen: {
      launchShowDuration: 0,
      launchAutoHide: true,
    },
  },
};

export default config;
EOF
else
  warn "capacitor.config.ts exists - leaving untouched"
fi

# --- step 3: ios project -----------------------------------------------------
if [[ ! -d ios ]]; then
  say "Building web assets"
  pnpm build
  say "Adding iOS platform"
  npx cap add ios
else
  say "ios/ already exists - running cap sync instead"
  pnpm build
  npx cap sync ios
fi

# --- step 4: app icon ---------------------------------------------------------
ICON_DEST="ios/App/App/Assets.xcassets/AppIcon.appiconset/AppIcon-512@2x.png"
APP_ICON="${APP_ICON:-}"

if [[ -z "$APP_ICON" && "$APP_ICON" != "skip" ]]; then
  say "App icon (1024x1024 PNG, no transparency/alpha channel)."
  echo "  Drag the file into this terminal or type the path."
  echo "  Press Enter to skip (a default Capacitor icon will be used)."
  read -rp $'\033[1;34m==>\033[0m '"Icon path: " APP_ICON
fi

if [[ -n "$APP_ICON" && "$APP_ICON" != "skip" ]]; then
  # Strip surrounding quotes (from drag-and-drop)
  APP_ICON="${APP_ICON%\"}"
  APP_ICON="${APP_ICON#\"}"
  APP_ICON="${APP_ICON%\'}"
  APP_ICON="${APP_ICON#\'}"

  [[ -f "$APP_ICON" ]] || die "Icon file not found: $APP_ICON"

  # Validate PNG
  icon_fmt=$(sips -g format "$APP_ICON" 2>/dev/null | awk '/format:/{print $2}')
  [[ "$icon_fmt" == "png" ]] || die "Icon must be PNG (got: $icon_fmt)"

  # Validate 1024x1024
  icon_w=$(sips -g pixelWidth "$APP_ICON" 2>/dev/null | awk '/pixelWidth:/{print $2}')
  icon_h=$(sips -g pixelHeight "$APP_ICON" 2>/dev/null | awk '/pixelHeight:/{print $2}')
  [[ "$icon_w" == "1024" && "$icon_h" == "1024" ]] || die "Icon must be 1024x1024 (got: ${icon_w}x${icon_h})"

  # Check alpha channel
  icon_alpha=$(sips -g hasAlpha "$APP_ICON" 2>/dev/null | awk '/hasAlpha:/{print $2}')
  if [[ "$icon_alpha" == "yes" ]]; then
    warn "Icon has an alpha channel. App Store will reject this."
    read -rp $'\033[1;34m==>\033[0m '"Remove alpha channel automatically? [Y/n] " rm_alpha
    if [[ -z "$rm_alpha" || "$rm_alpha" =~ ^[Yy] ]]; then
      sips -s hasAlpha false "$APP_ICON" --out "$APP_ICON" >/dev/null 2>&1
      say "Alpha channel removed"
    fi
  fi

  cp "$APP_ICON" "$ICON_DEST"
  say "App icon installed"
else
  warn "Skipping app icon — remember to replace it before App Store submission."
fi

# --- step 5: package.json scripts --------------------------------------------
if ! grep -q '"cap:sync:ios"' package.json; then
  say "Adding cap scripts to package.json"
  node -e '
    const fs=require("fs");
    const p=JSON.parse(fs.readFileSync("package.json","utf8"));
    p.scripts=p.scripts||{};
    p.scripts["cap:sync:ios"]="pnpm build && npx cap sync ios";
    p.scripts["cap:open:ios"]="npx cap open ios";
    p.scripts["ios"]="pnpm cap:sync:ios && pnpm cap:open:ios";
    fs.writeFileSync("package.json",JSON.stringify(p,null,2)+"\n");
  '
else
  say "cap scripts already in package.json - skipping"
fi

# =============================================================================
# PHASE B: Primitive backend auth configuration
# =============================================================================

say "Configuring Primitive backend for mobile auth..."

# Fetch current app settings
APP_JSON=$(npx primitive-admin apps get --json 2>/dev/null) || die "Failed to fetch app settings. Is primitive-admin configured for this app?"

otp_enabled=$(echo "$APP_JSON" | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8")); console.log(d.settings.otpEnabled === true)')
google_enabled=$(echo "$APP_JSON" | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8")); console.log(d.settings.googleOAuthEnabled === true)')
passkey_enabled=$(echo "$APP_JSON" | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8")); console.log(d.settings.passkeyEnabled === true)')
cors_origins=$(echo "$APP_JSON" | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8")); console.log((d.settings.corsAllowedOrigins||[]).join(","))')
cors_mode=$(echo "$APP_JSON" | node -e 'const d=JSON.parse(require("fs").readFileSync(0,"utf8")); console.log(d.settings.corsMode||"universal")')

# --- step 5: enable OTP auth -------------------------------------------------
if [[ "$otp_enabled" != "true" ]]; then
  say "Enabling OTP (email code) authentication"
  npx primitive-admin apps update --otp true
else
  say "OTP auth already enabled - skipping"
fi

# --- step 6: CORS origin for Capacitor ---------------------------------------
CAP_ORIGIN="capacitor://localhost"
if [[ "$cors_origins" != *"$CAP_ORIGIN"* ]]; then
  say "Adding $CAP_ORIGIN to CORS allowed origins"
  if [[ -n "$cors_origins" ]]; then
    new_origins="${cors_origins},${CAP_ORIGIN}"
  else
    new_origins="$CAP_ORIGIN"
  fi
  # If CORS mode is universal, switch to custom so the origins list is used
  if [[ "$cors_mode" == "universal" ]]; then
    npx primitive-admin apps update --cors-mode custom --cors-origins "$new_origins" --cors-credentials true
  else
    npx primitive-admin apps update --cors-origins "$new_origins" --cors-credentials true
  fi
else
  say "CORS already includes $CAP_ORIGIN - skipping"
fi

# --- step 7: handle Google OAuth + passkeys -----------------------------------
if [[ -n "$MOBILE_ONLY" ]]; then
  # Mobile-only mode: disable non-mobile auth methods
  say "MOBILE_ONLY mode: disabling Google OAuth and passkeys"
  npx primitive-admin apps update --google-oauth false --passkey false --magic-link false
else
  # Default: warn but don't disable (web users still need them)
  if [[ "$google_enabled" == "true" ]]; then
    warn "Google OAuth is enabled on this app."
    warn "Google Sign-In does NOT work inside Capacitor's WKWebView."
    warn "Your PrimitiveLogin component should hide Google sign-in when"
    warn "running in Capacitor. See step 6 output below."
  fi
  if [[ "$passkey_enabled" == "true" ]]; then
    warn "Passkeys are enabled. WebAuthn support in WKWebView is limited."
    warn "Consider hiding the passkey option on mobile."
  fi
fi

# =============================================================================
# PHASE C: Source code guidance
# =============================================================================

say "Capacitor + Primitive backend configured!"
echo ""

# Check if PrimitiveLogin uses magic_link and needs updating
if grep -rq 'emailAuthMethod="magic_link"\|emailAuthMethod='\''magic_link'\''' src/ 2>/dev/null; then
  warn "Found emailAuthMethod=\"magic_link\" in your source code."
  warn "Magic links open in Safari, not your app — they won't work on iOS."
  echo ""
  say "Source code changes needed for iOS auth compatibility."
  say "If you use Claude Code, run: /ios-adapt"
  say "  (skill available at: .claude/commands/ios-adapt.md)"
  say "Otherwise, manually update PrimitiveLogin to use OTP on mobile:"
  cat <<'CODEEOF'
     import { Capacitor } from '@capacitor/core';
     const isNative = Capacitor.isNativePlatform();

     <PrimitiveLogin :emailAuthMethod="isNative ? 'one_time_code' : 'magic_link'" ... >
CODEEOF
fi

# =============================================================================
# PHASE D: Optional simulator test
# =============================================================================

TEST_SIM="${TEST_SIM:-}"
if [[ -z "$TEST_SIM" ]]; then
  echo ""
  read -rp $'\033[1;34m==>\033[0m '"Test on the iOS Simulator now? [Y/n] " TEST_SIM
fi

if [[ -z "$TEST_SIM" || "$TEST_SIM" =~ ^[Yy] ]]; then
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

  if [[ -d ios/App/build/Debug-iphonesimulator/App.app ]]; then
    say "Build succeeded! Launching simulator..."

    # Pick a simulator — prefer one matching the installed SDK
    SIM_NAME=$(xcrun simctl list devices available 2>/dev/null | grep -oE 'iPhone [^(]+' | head -1 | sed 's/ *$//')
    if [[ -z "$SIM_NAME" ]]; then
      warn "No iOS Simulator found. Open Xcode > Settings > Components to install one."
    else
      xcrun simctl boot "$SIM_NAME" 2>/dev/null || true  # may already be booted
      open -a Simulator
      sleep 3
      xcrun simctl install booted ios/App/build/Debug-iphonesimulator/App.app
      xcrun simctl launch booted "$APP_ID"
      say "App launched on $SIM_NAME!"
    fi
  else
    warn "Build may have failed — check the xcodebuild output above."
  fi
fi

echo ""
say "Bootstrap complete!"
echo ""
say "Next steps:"
echo "  For device testing or TestFlight distribution:"
echo "    bash scripts/ios-deploy.sh              # interactive walkthrough"
echo "    bash scripts/ios-deploy.sh --device      # build + install on device"
echo "    bash scripts/ios-deploy.sh --archive     # archive for TestFlight"
