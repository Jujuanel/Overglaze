#!/bin/zsh
# Publishes what package.sh built (docs/release.md): tags the commit it was
# built from, pushes it, and creates the GitHub release with the DMG and the
# appcast. The release becomes the latest one, which the app's feed points at.
set -euo pipefail

ROOT=${0:A:h:h:h}
REPO=Jujuanel/Overglaze
OUT=$ROOT/build/release

fail() { print -u2 -- "publish.sh: $*"; exit 1 }

cd $ROOT
[[ -d $OUT/Overglaze.app ]] || fail "先运行 tools/release/package.sh"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $OUT/Overglaze.app/Contents/Info.plist)
TAG=v$VERSION
[[ $(<$OUT/commit) == $(git rev-parse HEAD) ]] \
    || fail "构建来自 $(<$OUT/commit)，不是当前提交 $(git rev-parse HEAD)，或构建时有未提交的改动；提交后重新运行 package.sh"
[[ -s $OUT/notes.md ]] || fail "CHANGELOG.md 没有 $VERSION 的段落"
[[ $(gh api user -q .login) == Jujuanel ]] || fail "gh 当前账户不是 Jujuanel（gh auth switch）"
git rev-parse -q --verify refs/tags/$TAG >/dev/null && fail "标签 $TAG 已存在"

git tag $TAG
git push origin HEAD:main $TAG
gh release create $TAG --repo $REPO --verify-tag --title "Overglaze $VERSION" --notes-file $OUT/notes.md \
    $OUT/Overglaze-$VERSION.dmg $OUT/appcast/appcast.xml
