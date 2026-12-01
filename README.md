# Overglaze

在 Dock 图标上显示 AI 编程 App 的用量和余额。

Overglaze 常驻菜单栏，在 Claude、Antigravity、DeepSeek Harness 的 Dock 图标上叠加一层水位：5 小时或每周的已用额度、DeepSeek Harness 的余额，指针悬停时显示重置倒计时。读数来自这些 App 已有的本机数据和登录状态，不需要在 Overglaze 里登录。

## 安装

1. 从 [Releases](https://github.com/Jujuanel/Overglaze/releases/latest) 下载 `Overglaze-<版本>.dmg`，把 Overglaze 拖进「应用程序」。
2. 第一次打开：Overglaze 没有经过 Apple 公证，macOS 会提示无法验证。打开「系统设置 › 隐私与安全性」，在「安全性」下点「仍要打开」。也可以在终端执行：

   ```bash
   xattr -dr com.apple.quarantine /Applications/Overglaze.app
   ```

3. 按提示在「系统设置 › 隐私与安全性 › 辅助功能」里允许 Overglaze。它用辅助功能找到 Dock 中图标的位置，只读取 Dock 的布局。

之后的版本在 App 内更新：默认每天检查一次，也可以在「设置 › 通用」里手动检查。

系统要求：macOS 14 或更高，Apple 芯片和 Intel 都可以。

## 从源码构建

用 Xcode 27 打开 `Overglaze.xcodeproj`。工程用作者的自签名证书签名；没有这张证书时，在命令行用临时签名构建（每次构建后需要重新允许辅助功能）：

```bash
xcodebuild -project Overglaze.xcodeproj -scheme Overglaze -configuration Debug CODE_SIGN_IDENTITY=- build
```

架构和各 App 的取数方式见 [docs/](docs/)。

## 许可

[MIT](LICENSE)。内含 [Sparkle](https://github.com/sparkle-project/Sparkle)（MIT）和 [zstd](https://github.com/facebook/zstd) 解码器（BSD）。
