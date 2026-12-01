本应用是常驻后台的轻量 Mac 工具。电池续航，内存、CPU 占用是核心体验。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/architecture.md](docs/architecture.md) | 模块划分与实现方式 |
| [docs/design/overlay.md](docs/design/overlay.md) | Dock 图标叠加层的设计规范 |
| [docs/design/app.md](docs/design/app.md) | App 图标、菜单栏面板、设置窗口的设计规范 |
| [docs/usage-sources.md](docs/usage-sources.md) | 各 App 用量的取数方式 |
| [docs/quota-shapes.md](docs/quota-shapes.md) | 各家额度形态 |
| [BACKLOG.md](BACKLOG.md) | 待办和已知 BUG |

## 发布与分发

开发者未加入 Apple 开发者计划：不做公证，不上架 App Store。项目开源，安装包直接提供下载。

- 最低支持系统：macOS 14
- 架构：arm64 + x86_64 通用二进制
- Bundle ID：`dev.jujuanel.overglaze`；App 名称：`Overglaze`。两者固定不变，系统权限和更新都靠它们识别 App。
- 不开启 App Sandbox
- 不开启 Hardened Runtime。它只是公证的前提；自签名证书没有 Team ID，开启后会拒绝加载 App 自带的框架。

## 代码签名

- 开发构建和发布构建都用同一张自签名代码签名证书 `Jujuanel Self-Signed`（有效期 50 年）签名，不用 ad-hoc 签名。原因：系统权限（辅助功能等）按签名中的 Bundle ID + 证书识别 App。证书不变，权限在重新编译和更新后保留；ad-hoc 签名每次编译都不同，权限随之失效。

## 自动更新

- 接入 Sparkle 2：支持自动检查更新，或用户手动检查，有更新时由用户选择是否更新。