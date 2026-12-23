# Kangaroo Native

面向 Apple 芯片 Mac 的本地 Markdown 笔记应用，使用 Swift 和 AppKit。笔记、图片和附件保存在自己的文件夹里，日记、日历和待办可以互相跳转。

[原生版介绍](https://jowisdom.github.io/Kangaroo-Mac/) · [开发与兼容性说明](native-mac/README.md) · [跨平台 Kangaroo](https://github.com/Jowisdom/Kangaroo)

## 本地构建

需要 Apple 芯片、macOS 13 或以上版本，以及 Swift 6.2 或更新的 macOS 工具链。

```sh
git clone https://github.com/Jowisdom/Kangaroo-Mac.git
cd Kangaroo-Mac
swift build --package-path native-mac
native-mac/.build/debug/KangarooCoreChecks
swift run --package-path native-mac KangarooNative
```

原生应用源码位于 `native-mac/`。仓库根目录的编辑器源码供兼容性对照检查使用。原生 Swift 构建和运行通过 Swift Package Manager 完成。

公开源码来自原始开发分支 `codex/native-macos` 的 2.0.233 提交 `4ae9f2f8`。
