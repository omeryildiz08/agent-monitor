#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

# SPM may use the global module cache while compiling the manifest.
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$root/.build/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"

swift_options=(--cache-path "$root/.build/cache" --config-path "$root/.build/config" --security-path "$root/.build/security")
swift build "${swift_options[@]}" "$@"
bin="$(swift build "${swift_options[@]}" "$@" --show-bin-path)"
app="$root/dist/Agent Monitor.app"
contents="$app/Contents"

mkdir -p "$contents/MacOS" "$contents/Helpers"
install -m 755 "$bin/AgentMonitor" "$contents/MacOS/AgentMonitor"
install -m 755 "$bin/agent-monitor-hook" "$contents/Helpers/agent-monitor-hook"
if [[ -d "$bin/GRDB_GRDB.bundle" ]]; then
    mkdir -p "$contents/Resources"
    ditto "$bin/GRDB_GRDB.bundle" "$contents/Resources/GRDB_GRDB.bundle"
fi

cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.agentmonitor.local</string>
    <key>CFBundleName</key><string>Agent Monitor</string>
    <key>CFBundleDisplayName</key><string>Agent Monitor</string>
    <key>CFBundleExecutable</key><string>AgentMonitor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$contents/Helpers/agent-monitor-hook"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
