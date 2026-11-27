#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cd "$project_dir"
signing_identity="${SIGNING_IDENTITY:-}"
if [[ "$signing_identity" == "-" ]]; then
    echo "不支持 ad-hoc 签名，请指定 Apple 开发者证书。" >&2
    exit 1
fi
if [[ -z "$signing_identity" ]]; then
    signing_identities=("${(@f)$(security find-identity -v -p codesigning | awk '/[0-9]+\) [A-F0-9]{40} / {print $2}')}" )
    if (( ${#signing_identities} != 1 )) || [[ -z "${signing_identities[1]}" ]]; then
        echo "未找到唯一的签名证书，请通过 SIGNING_IDENTITY 指定开发者证书名称或 SHA-1。" >&2
        exit 1
    fi
    signing_identity="${signing_identities[1]}"
fi
swift build -c release
binary_dir="$(swift build -c release --show-bin-path)"
app_dir="$project_dir/dist/SayIt.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$binary_dir/SayIt" "$app_dir/Contents/MacOS/SayIt"
cp "$project_dir/Assets/AppIcon.icns" "$project_dir/Assets/MenuBarIcon.png" "$app_dir/Contents/Resources/"
cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>SayIt</string>
    <key>CFBundleIdentifier</key><string>com.llh.sayit</string>
    <key>CFBundleName</key><string>SayIt</string>
    <key>CFBundleDisplayName</key><string>SayIt</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict><key>default</key><string>用 SayIt 翻译</string></dict>
            <key>NSMessage</key><string>translateSelection</string>
            <key>NSPortName</key><string>SayIt</string>
            <key>NSSendTypes</key>
            <array><string>NSStringPboardType</string><string>public.utf8-plain-text</string></array>
            <key>NSRequiredContext</key><dict/>
        </dict>
    </array>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST
codesign --force --sign "$signing_identity" --identifier com.llh.sayit "$app_dir"
codesign --verify --strict "$app_dir"
echo "已构建：$app_dir"
