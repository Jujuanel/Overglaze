#!/bin/zsh
# Builds a release into build/release/ (docs/release.md): the universal app
# signed with the self-signed certificate, its DMG, and the appcast with this
# version added to the one already published. Arguments go to xcodebuild as
# build setting overrides, e.g. MARKETING_VERSION=0.9.0 for a test build.
set -euo pipefail

ROOT=${0:A:h:h:h}
IDENTITY="Jujuanel Self-Signed"
REPO=Jujuanel/Overglaze
KEY_FILE=${SPARKLE_KEY_FILE:-$HOME/.config/overglaze/sparkle_ed25519}
OUT=$ROOT/build/release
DERIVED=$OUT/DerivedData
APP=$OUT/Overglaze.app
FEED=$OUT/appcast

fail() { print -u2 -- "package.sh: $*"; exit 1 }

[[ -r $KEY_FILE ]] || fail "找不到 Sparkle 私钥 $KEY_FILE"
cd $ROOT
rm -rf $APP $OUT/*.dmg(N) $OUT/notes.md $OUT/commit $FEED

print "==> 构建"
xcodebuild -project Overglaze.xcodeproj -scheme Overglaze -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath $DERIVED -quiet "$@" clean build
ditto $DERIVED/Build/Products/Release/Overglaze.app $APP
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $APP/Contents/Info.plist)
COMMIT=$(git rev-parse HEAD)
[[ -z $(git status --porcelain) ]] || COMMIT+=-dirty
print -r -- $COMMIT > $OUT/commit

print "==> 签名 $VERSION"
# Sparkle ships Autoupdate and Updater.app ad-hoc signed with Hardened Runtime;
# all code is re-signed inside out with the app's certificate and no Hardened
# Runtime. The XPC services serve sandboxed apps only.
FW=$APP/Contents/Frameworks/Sparkle.framework
rm -rf $FW/XPCServices $FW/Versions/B/XPCServices
CODE=($FW/Versions/B/Autoupdate $FW/Versions/B/Updater.app $FW $APP)
for code in $CODE; do
    codesign --force --sign $IDENTITY --timestamp=none $code
done

print "==> 校验"
codesign --verify --deep --strict $APP || fail "签名校验失败"
for code in $CODE; do
    info=$(codesign -dvv $code 2>&1)
    [[ $info == *"Authority=$IDENTITY"* ]] || fail "$code 不是用 $IDENTITY 签名的"
    [[ $info != *runtime* ]] || fail "$code 开启了 Hardened Runtime"
done
for binary in $APP/Contents/MacOS/Overglaze $FW/Versions/B/Sparkle $FW/Versions/B/Autoupdate \
              $FW/Versions/B/Updater.app/Contents/MacOS/Updater; do
    [[ $(lipo -archs $binary) == "x86_64 arm64" ]] || fail "$binary 不是通用二进制：$(lipo -archs $binary)"
done
for minos in $(vtool -show-build $APP/Contents/MacOS/Overglaze | awk '$1 == "minos" { print $2 }'); do
    [[ $minos == 14.0 ]] || fail "最低系统版本是 $minos，应为 14.0"
done

print "==> DMG"
DMG=$OUT/Overglaze-$VERSION.dmg
STAGE=$(mktemp -d)
ditto $APP $STAGE/Overglaze.app
ln -s /Applications $STAGE/Applications
hdiutil create -quiet -volname Overglaze -srcfolder $STAGE -fs APFS -format ULFO $DMG
rm -rf $STAGE

print "==> appcast"
mkdir -p $FEED
http=$(curl -sSL -o $FEED/appcast.xml -w '%{http_code}' https://github.com/$REPO/releases/latest/download/appcast.xml)
case $http in
    200) ;;
    404) rm $FEED/appcast.xml ;;  # nothing published yet
    *) fail "下载已发布的 appcast 失败（HTTP $http）" ;;
esac
cp $DMG $FEED/
# This version's section of CHANGELOG.md, for Sparkle and the GitHub release.
awk -v heading="## $VERSION" '
    $0 == heading { on = 1; next }
    /^## / { on = 0 }
    on && (NF || text != "") { text = text $0 "\n" }
    END { sub(/\n+$/, "\n", text); printf "%s", text }' CHANGELOG.md > $OUT/notes.md
if [[ -s $OUT/notes.md ]]; then
    cp $OUT/notes.md $FEED/Overglaze-$VERSION.md
else
    print -u2 -- "package.sh: CHANGELOG.md 没有 $VERSION 的段落，这一版没有更新说明"
fi
$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast \
    --ed-key-file $KEY_FILE \
    --download-url-prefix https://github.com/$REPO/releases/download/v$VERSION/ \
    --link https://github.com/$REPO \
    --embed-release-notes --maximum-deltas 0 \
    $FEED

print "\n$APP\n$DMG\n$FEED/appcast.xml"
