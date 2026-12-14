# Zipic

Zipic 是一个使用 `SwiftUI + AppKit + ImageIO` 编写的原生 macOS 图片压缩工具，交互和操作流程参考了图压官网产品，但工程本身是一个独立实现，面向 Apple Silicon 的本地运行场景。

- 中文显示名：`图缩`
- 英文显示名：`Zipic`
- 根据系统或 macOS 为此应用指定的语言自动选择简体中文、繁體中文或 English；未匹配时继续按系统首选语言列表查找

![图缩中文工作台](docs/screenshots/workbench-zh-Hans.png)

[1.3.0 访达快捷操作与验证](docs/RELEASE-1.3.0.md) · [1.2.0 同机对照方法](scripts/benchmark/QUEUE.md) · [1.1.1 历史实测](docs/RELEASE-1.1.1.md)

## 右键压缩

把解压后的 `Zipic.app` 移到“应用程序”，打开一次即可退出。以后在访达选中一张或多张图片，**右键 → 图缩 ▸**，从系统菜单直接选操作，不会打开工作台。此入口须先在图缩设置里打开「访达扩展设置」并启用「图缩访达扩展」，目前只在本地「下载」和「图片」目录内出现。其他目录、不支持扩展的云目录或未启用扩展时，继续用 **右键 → 服务 → 图缩…**。

[1.3.1 访达一级菜单及验收说明](docs/RELEASE-1.3.1.md)

| 操作 | 结果 |
| --- | --- |
| 压缩不覆盖 | 在原目录生成 `照片-compressed.jpg`；重名会加 `-2` 等编号。 |
| 压缩成 WebP | 另存为 `照片.webp`，支持静态透明图片，内置编码器。 |
| 压缩并格式转换 | 全选 JPG/JPEG 时转 PNG；全选 PNG 时转 JPG，透明区域铺白。混合格式不显示这一项。 |
| 压缩覆盖 | 只在原格式的结果更小时替换原文件。**不进入工作台恢复列表**，重要照片请先选“不覆盖”。 |

默认目标 **3×**。按 `⌘,` 打开图缩设置，可调为 1–10×。3× 表示尝试把文件压到原体积的三分之一，不缩小像素尺寸。已压缩图片、无损 PNG 和跨格式转换不保证达到该目标。处理时屏幕上方显示小进度浮窗，完成即消失；失败时只提示一次，并汇总失败数。找不到入口时，先在图缩设置中点“刷新右键菜单”。[详细说明](docs/RELEASE-1.3.0.md)

## 工作台功能

- 拖拽或手动选择图片后自动开始压缩，持续添加文件也会排入同一队列，可停止或重试
- 批量处理 `JPG / PNG / GIF / SVG / WebP / HEIC / TIFF / BMP`
- 支持设置宽度、高度，并可保持原始宽高比
- 支持按压缩强度或目标文件大小压缩
- 默认原格式，支持转换为 `WebP`、`PNG`、`JPG`；HEIC/TIFF/BMP 原格式取决于系统编码器
- 默认保留原图，在原目录另存；同名输出自动避让。在工作台覆盖原图须本次会话确认，可在当前列表恢复备份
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

需要完整打包才能测试访达服务和内置 WebP。脚本会下载并校验 [libwebp 1.6.0 源码](https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz)，也可设置 `ZIPIC_WEBP_SOURCE` 指向同一压缩包的绝对路径。使用已打包的应用不需要另装依赖。

```bash
ZIPIC_RELEASE_SDK=27.2 ZIPIC_RUN_TESTS=1 ./build_app.sh
./scripts/verify_release.sh
```

打包完成后会产出：

- `dist/Zipic.app`
- `dist/Zipic-arm64.zip`

[GitHub Releases](https://github.com/cxcboss/Zipic/releases) 仅上传验证过的 `Zipic-arm64.zip`，校验文件仅用于本地验证。旧版本仍保留在 Releases 和 Git 历史中。

## 实现说明

- 访达服务与动态菜单在 [Sources/ZipicQuick](Sources/ZipicQuick)，批量策略在 [FinderCompression.swift](Sources/TuyaCore/FinderCompression.swift)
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
