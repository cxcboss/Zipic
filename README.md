# Zipic

Zipic 是一个使用 `SwiftUI + AppKit + ImageIO` 编写的原生 macOS 图片压缩工具，交互和操作流程参考了图压官网产品，但工程本身是一个独立实现，面向 Apple Silicon 的本地运行场景。

- 中文显示名：`图缩`
- 英文显示名：`Zipic`
- 根据系统或 macOS 为此应用指定的语言自动选择简体中文、繁體中文或 English；未匹配时继续按系统首选语言列表查找

![图缩中文工作台](docs/screenshots/workbench-zh-Hans.png)

[1.2.0 同机对照方法](scripts/benchmark/QUEUE.md) · [1.1.1 历史实测](docs/RELEASE-1.1.1.md)

## 功能

- 拖拽或手动选择图片后自动开始压缩，持续添加文件也会排入同一队列，可停止或重试
- 批量处理 `JPG / PNG / GIF / SVG / WebP / HEIC / TIFF / BMP`
- 支持设置宽度、高度，并可保持原始宽高比
- 支持按压缩强度或目标文件大小压缩
- 默认原格式，支持转换为 `WebP`、`PNG`、`JPG`；HEIC/TIFF/BMP 原格式取决于系统编码器
- 默认保留原图，在原目录另存；同名输出自动避让。覆盖原图须本次会话确认，可在当前列表恢复备份
- 自动跟随系统浅色和深色模式
- 空闲时每天至多自动检查一次 GitHub 正式版，也可从应用菜单手动检查。确认更新后由默认浏览器直接下载安装包，不上传图片。
- 静态图片根据 CPU 和内存预算限量并行；覆盖、恢复、动画与矢量图按序处理。不变小的同尺寸同格式图片保留原文件
- 矢量 SVG 仅调整根节点；GIF 保留动画，暂不转换 APNG、动画 WebP 及其他多页图片
- 可选择 JPEG 铺白透明背景或原格式保留透明度；目标大小未达到时明确提示

## 图标

- App 图标源文件: [Assets/AppIcon-source.png](Assets/AppIcon-source.png)
- 默认使用仓库内的图标源图生成 `.icns`
- 重新生成图标: `./scripts/generate_icon.sh`

## 运行要求

- macOS 14 或更高版本
- Apple Silicon (`arm64`)
- 发行构建：Xcode 27.2 / macOS 27.2 SDK。源码保持 Swift 6 模式，最低系统为 macOS 14。

## 本地开发

```bash
swift build
swift test
open .build/arm64-apple-macosx/debug/Zipic
```

## 打包

```bash
./build_app.sh
./scripts/verify_release.sh
```

打包完成后会产出：

- `dist/Zipic.app`
- `dist/Zipic-arm64.zip`

[GitHub Releases](https://github.com/cxcboss/Zipic/releases) 仅上传验证过的 `Zipic-arm64.zip`，校验文件仅用于本地验证。旧版本仍保留在 Releases 和 Git 历史中。

## 实现说明

- 核心压缩逻辑在 [Sources/TuyaCore/CompressionEngine.swift](Sources/TuyaCore/CompressionEngine.swift)
- 界面状态管理在 [Sources/Zipic/AppState.swift](Sources/Zipic/AppState.swift)
- 主窗口布局在 [Sources/Zipic/MainWindowView.swift](Sources/Zipic/MainWindowView.swift)
- 打包脚本使用已提交的图标、复制 Swift 运行时、写入 `Info.plist` 并执行 ad-hoc 签名
- 打包脚本会复制三种语言的 `Localizable.strings` 及 `InfoPlist.strings`，让 Finder 中的应用名跟随系统语言

## 说明修正

- 仓库对外项目名统一为 `Zipic`
- App 在中文系统中显示为 `图缩`，英文系统中显示为 `Zipic`
- App 产物统一为 `Zipic.app` 和 `Zipic-arm64.zip`
- 文档中的运行与打包路径全部按当前仓库结构更新

## 发布备注

由于当前使用的是本地 ad-hoc 签名，若要面向更多机器分发，后续仍建议补充 Developer ID 签名和 notarization。发布前对实际 zip 解压、版本、架构、资源、签名与 SHA-256 做验证。
