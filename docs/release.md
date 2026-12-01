# 发布与自动更新

安装包和 appcast 都放在 GitHub Releases（`Jujuanel/Overglaze`），App 内用 Sparkle 2 更新。更新相关的界面见 [design/app.md](design/app.md#更新)。

## 发布一个版本

1. 改工程的 `MARKETING_VERSION`（`CFBundleVersion` 取同一个值，Sparkle 按它比较新旧）；在 [CHANGELOG.md](../CHANGELOG.md) 顶部加 `## <版本>` 段落，写给用户看的更新说明；提交。
2. `tools/release/package.sh`：产物在 `build/release/`。
   - 用 `-destination 'generic/platform=macOS'` 构建 Release，得到 x86_64 + arm64 通用二进制。
   - 重签：Sparkle 的 SPM 发行包里，`Autoupdate` 和 `Updater.app` 是 ad-hoc 签名并开着 Hardened Runtime。脚本删掉只供沙盒 App 用的 XPC 服务，再由内向外把 `Autoupdate`、`Updater.app`、`Sparkle.framework`、`Overglaze.app` 全部用 `Jujuanel Self-Signed` 重签，不开 Hardened Runtime。
   - 校验：`codesign --verify --deep --strict`、每段代码的签名证书、各二进制的架构、最低系统 14.0。任一项不符即中止。
   - `Overglaze-<版本>.dmg`：APFS + LZFSE，内含 App 和「应用程序」的替身。网页下载和 Sparkle 更新用同一个文件。
   - appcast：先下载最新 Release 上的 `appcast.xml`，再用 `generate_appcast` 加入这一版（保留最近 3 个版本），下载地址指向 `releases/download/v<版本>/`，更新说明取 CHANGELOG 的段落嵌入。
   - 脚本参数原样传给 xcodebuild，如 `MARKETING_VERSION=0.9.0` 打一个测试用的旧版本。
3. `tools/release/publish.sh`：确认产物来自当前提交且构建时没有未提交的改动、CHANGELOG 有这一版、`gh` 账户是 `Jujuanel`；然后打 `v<版本>` 标签，推送 `main` 和标签，创建 Release 并上传 DMG 和 `appcast.xml`。新 Release 成为 latest，App 的 feed 随之指向它。

## 更新机制

- `Overglaze/Info.plist` 是 Sparkle 的配置，构建时与生成的 Info.plist 合并：
  - `SUFeedURL`：`https://github.com/Jujuanel/Overglaze/releases/latest/download/appcast.xml`。
  - `SUEnableAutomaticChecks`：默认自动检查（每天一次），不弹 Sparkle 的权限询问；用户在通用页关闭。
  - `SUAllowsAutomaticUpdates` 为否：不提供自动下载安装。
  - `SUVerifyUpdateBeforeExtraction`、`SURequireSignedFeed`：解压前校验安装包的 EdDSA 签名，appcast 也必须签名。
- `App/Updater.swift` 持有 `SPUStandardUpdaterController`，实现温和提醒（后台定时检查发现的更新交给菜单栏面板提示）。
- Sparkle 安装前要求安装包的 EdDSA 签名能用旧版本的公钥验证，或新旧 App 的代码签名身份一致；新 App 的代码签名损坏则拒绝。安装后解除新 App 的隔离属性，所以更新后不再经过 Gatekeeper。
- 辅助功能权限按代码签名的指定要求（Bundle ID + 证书）识别 App，更新后权限保留。

## EdDSA 密钥

- 私钥：`~/.config/overglaze/sparkle_ed25519`（32 字节种子的 base64，权限 600），不进仓库；`SPARKLE_KEY_FILE` 可指定别的位置。公钥：Info.plist 的 `SUPublicEDKey`。
- 没有 Developer ID 就无法轮换密钥：私钥丢失后，已安装的版本再也收不到更新，只能让用户重新下载安装。

## 测试更新

1. `tools/release/package.sh MARKETING_VERSION=0.9.0`，把 `build/release/Overglaze.app` 拷到 `/Applications`。
2. 再打包新版本，把 DMG 和同名 `.md` 更新说明放进一个目录 `<feed>`，生成指向本地的 appcast 并起服务：

   ```bash
   build/release/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file ~/.config/overglaze/sparkle_ed25519 --download-url-prefix http://127.0.0.1:8732/ --embed-release-notes <feed>
   python3 -m http.server 8732 --bind 127.0.0.1 --directory <feed>
   ```

3. 让 App 读本地 feed（user defaults 优先于 Info.plist），并让定时检查在启动约 30 秒后触发，以测试温和提醒；手动检查不需要第二条：

   ```bash
   defaults write dev.jujuanel.overglaze SUFeedURL http://127.0.0.1:8732/appcast.xml
   defaults write dev.jujuanel.overglaze SULastCheckTime -date "$(date -u -v-1d -v+30S '+%Y-%m-%d %H:%M:%S +0000')"
   ```

4. 测完 `defaults delete dev.jujuanel.overglaze SUFeedURL`，否则这台机器上的 Overglaze 一直读本地 feed。
