#!/usr/bin/env bash
# bootstrap-ios.sh - Add Capacitor + iOS to a Primitive app.
# Idempotent: safe to re-run. Detects existing state and skips completed steps.
#
# Usage:
#   bash bootstrap-ios.sh              # interactive prompts
#   APP_ID=com.foo.bar APP_NAME=Foo bash bootstrap-ios.sh  # non-interactive

set -euo pipefail

say()  { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[!]\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m[x]\033[0m %s\n" "$*" >&2; exit 1; }

# --- preflight ---------------------------------------------------------------
[[ -f package.json ]] || die "Run this from the root of a Primitive app (no package.json found)."
command -v pnpm >/dev/null || die "pnpm is required."
command -v npx  >/dev/null || die "npx is required."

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

# --- step 4: package.json scripts --------------------------------------------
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

say "Done. Next steps:"
cat <<'EOF'
  1. Replace ios/App/App/Assets.xcassets/AppIcon.appiconset/AppIcon-512@2x.png with your 1024x1024 icon
  2. Set email-auth-method="one_time_code" on <PrimitiveLogin>
  3. Register Bundle ID at developer.apple.com
  4. Run: pnpm ios
EOF
