#!/bin/bash
# 编译 VideoGrab，打包下载内核和支持刘海呼出的后台应用（LSUIElement）
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="VideoGrab"
APP_VERSION="3.0.6"   # 应用版本：同时写入 Info.plist 的两个版本字段；发版打 tag 时与此保持一致
CONFIG="release"
export MACOSX_DEPLOYMENT_TARGET=14.0
BUILD_DIR=".build/${CONFIG}"
OUTPUT_DIR="$PWD/dist/$APP_VERSION"
mkdir -p "$OUTPUT_DIR"
STAGING="$(mktemp -d "$OUTPUT_DIR/.stage.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP_BUNDLE="$STAGING/$APP_NAME.app"
BIN_DIR="Resources/bin"

# 内核版本与 sha256 指纹锁定：保证每次构建拿到完全相同、未被篡改的二进制。
# 升级时改版本号；指纹取 GitHub release 页 asset 的 digest 字段（或下载后 shasum -a 256 现算）。
YTDLP_VERSION="2026.08.19"
YTDLP_SHA256="0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202"

YTDLP_URL="https://github.com/yt-dlp/yt-dlp/releases/download/${YTDLP_VERSION}/yt-dlp_macos"

echo "==> 准备下载内核到 ${BIN_DIR}"
mkdir -p "${BIN_DIR}"

# 校验并按需下载：已有文件指纹不符（半截下载/被改动）也会重新拉取
fetch_kernel() {
    local name="$1" url="$2" want="$3" dest="$4"
    if [ -f "${dest}" ]; then
        if echo "${want}  ${dest}" | shasum -a 256 -c - >/dev/null 2>&1; then
            echo "    ${name} 已存在且指纹匹配，跳过"
            return 0
        fi
        echo "    ${name} 已存在但指纹不符，重新下载…"
        echo "    保留旧文件直到新的校验通过"
    fi
    echo "    下载 ${name}…"
    local tmp="$STAGING/kernel-$name"
    curl -fL --retry 3 -o "$tmp" "$url"
    echo "$want  $tmp" | shasum -a 256 -c -
    mv "$tmp" "$dest"
    echo "${want}  ${dest}" | shasum -a 256 -c -   # 指纹不符会非零退出，set -e 直接终止构建
    chmod +x "${dest}"
}

fetch_kernel "yt-dlp" "${YTDLP_URL}" "${YTDLP_SHA256}" "${BIN_DIR}/yt-dlp"
# Only reuse a local build if both its source list and the executable still match.
MEDIA=".build/oss"
if [ ! -f "$MEDIA/MediaSources.tar.gz" ] || [ ! -f "$MEDIA/licenses/yt-dlp/LICENSE" ] || \
    ! shasum -a 256 -c "$MEDIA/build.sha256" >/dev/null 2>&1; then
    scripts/build-media.sh
fi
config="$("$BIN_DIR/ffmpeg" -version)"
if [[ "$config" == *--enable-nonfree* || "$config" != *--enable-libass* || "$config" != *--enable-libx264* ]]; then
    echo "FFmpeg configuration is unsuitable for release." >&2
    exit 1
fi
cp "$MEDIA/MediaSources.tar.gz" "$STAGING/"

# 去除可能的隔离属性
xattr -dr com.apple.quarantine "${BIN_DIR}" 2>/dev/null || true

echo "==> 编译（${CONFIG}）"
swift build -c "$CONFIG"
# Include the deployment target in cgo's cache key as well as the final link.
export CGO_CFLAGS="-O2 -g -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export CGO_CXXFLAGS="$CGO_CFLAGS"
export CGO_LDFLAGS="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
(cd engine && go mod verify && go build -mod=readonly -trimpath -ldflags="-s -w" -o "../$BUILD_DIR/vg-engine" .)

echo "==> 组装 ${APP_BUNDLE}"

mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources/bin"

cp "${BUILD_DIR}/${APP_NAME}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "$BUILD_DIR/vg-engine" "$APP_BUNDLE/Contents/Resources/bin/vg-engine"
cp "$BIN_DIR/yt-dlp"  "${APP_BUNDLE}/Contents/Resources/bin/yt-dlp"
cp "${BIN_DIR}/ffmpeg"  "${APP_BUNDLE}/Contents/Resources/bin/ffmpeg"
chmod +x "${APP_BUNDLE}/Contents/Resources/bin/"*

# 可选图标
ICON_SRC="Assets/AppIcon.png"
if [ -f "${ICON_SRC}" ]; then
    echo "==> 生成应用图标"
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "${ICONSET}"
    for size in 16 32 64 128 256 512; do
        sips -z "${size}" "${size}"         "${ICON_SRC}" --out "${ICONSET}/icon_${size}x${size}.png"   >/dev/null
        sips -z "$((size*2))" "$((size*2))" "${ICON_SRC}" --out "${ICONSET}/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "${ICONSET}" -o "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
    rm -rf "$(dirname "${ICONSET}")"
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.${APP_NAME}</string>
    <key>CFBundleVersion</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

LICENSES="$APP_BUNDLE/Contents/Resources/Licenses"
mkdir -p "$LICENSES"
cp LICENSE "$LICENSES/VideoGrab.txt"
cp docs/components.md "$LICENSES/"
cp -R "$MEDIA/licenses/." "$LICENSES/"
cp docs/yt-dlp-THIRD_PARTY_LICENSES.txt "$LICENSES/yt-dlp/THIRD_PARTY_LICENSES.txt"
(cd engine && go list -m -f '{{if not .Main}}{{.Path}} {{.Version}}{{end}}' all) > "$LICENSES/go-modules.txt"
(cd engine && go list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}}|{{.Dir}}{{end}}{{end}}' . | sort -u) |
while IFS='|' read -r dependency dir; do
    [ -n "$dir" ] || continue
    for file in "$dir"/LICENSE* "$dir"/COPYING* "$dir"/NOTICE*; do
        if [ -f "$file" ]; then
            dest="$LICENSES/go/$dependency"
            mkdir -p "$dest"
            cp "$file" "$dest/"
        fi
    done
done
SIGN_IDENTITY="${VG_CODESIGN_IDENTITY:--}"
echo "==> 本地签名和校验 (${SIGN_IDENTITY})"
for bin in "$APP_BUNDLE"/Contents/Resources/bin/*; do
    otool -arch arm64 -l "$bin" | awk '/cmd LC_BUILD_VERSION/ { build=1 }
        build && /minos/ { found=1; if ($2+0 > 14) exit 1 }
        END { if (!found) exit 1 }' || { echo "Check macOS deployment target for $bin" >&2; exit 1; }
    if [ "$SIGN_IDENTITY" != "-" ] || ! codesign --verify "$bin" 2>/dev/null; then
        codesign --force --sign "$SIGN_IDENTITY" "$bin"
    fi
done
codesign --force --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$STAGING/VideoGrab.zip"
mkdir "$STAGING/image"
ditto "$APP_BUNDLE" "$STAGING/image/VideoGrab.app"
ln -s /Applications "$STAGING/image/Applications"
hdiutil create -quiet -volname "VideoGrab" -srcfolder "$STAGING/image" -format UDZO "$STAGING/VideoGrab.dmg"
(cd "$STAGING" && shasum -a 256 VideoGrab.zip VideoGrab.dmg MediaSources.tar.gz > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
HASH="$(awk 'NR==1{print $1}' "$STAGING/SHA256SUMS")"
printf '{"version":"%s","asset":"VideoGrab.zip","sha256":"%s"}\n' "$APP_VERSION" "$HASH" > "$STAGING/manifest.json"
if [ -e "$OUTPUT_DIR/VideoGrab.app" ]; then
    mv "$OUTPUT_DIR/VideoGrab.app" "$STAGING/previous.app"
fi
mv "$APP_BUNDLE" "$OUTPUT_DIR/"
mv "$STAGING"/{VideoGrab.zip,VideoGrab.dmg,manifest.json,SHA256SUMS,MediaSources.tar.gz} "$OUTPUT_DIR/"
echo "==> 完成 $OUTPUT_DIR"
