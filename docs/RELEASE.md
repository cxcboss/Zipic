# Zipic 发布流程

版本的唯一来源为仓库根目录 `VERSION`。在提交、打包及创建发布前核对该版本与 tag 一致。

1. 使用 Xcode 27.2，设置 `export ZIPIC_RELEASE_SDK=27.2`；运行 `xcodebuild -showsdks`，确认已选择发行 SDK。
2. `ZIPIC_RUN_TESTS=1 ./build_app.sh` 使用固定哈希的 libwebp 源码，检测内置 WebP、工作台和访达服务。裸跑 `swift test` 不含完整的打包编码器。构建输出 `dist/Zipic.app`、`dist/Zipic-arm64.zip` 和对应 SHA-256。
3. 执行 `./scripts/verify_release.sh`，也可手动解压并验证实际交付的安装包：

```bash
(cd dist && shasum -a 256 -c Zipic-arm64.zip.sha256)
TMP_DIR=$(mktemp -d)
ditto -x -k dist/Zipic-arm64.zip "$TMP_DIR"
codesign --verify --deep --strict "$TMP_DIR/Zipic.app"
plutil -p "$TMP_DIR/Zipic.app/Contents/Info.plist"
file "$TMP_DIR/Zipic.app/Contents/MacOS/Zipic"
```

4. 按 [访达验收单](RELEASE-1.3.0.md#验收单) 抽测实际入口。只提交源码、测试与文档；不要把新构建包写入 Git 历史。
5. 发布对应的 GitHub Release，仅上传经验证的 `Zipic-arm64.zip`，不上传校验文件、构建日志或调试包。通过 GitHub 发布资产的 SHA-256 与本地记录或重新下载的文件比对，核实版本、来源与内容。旧版本不覆盖。

签名仍为 ad-hoc，本项目无 Developer ID 公证凭据；Apple Silicon macOS 14+ 可用性应在兼容设备测试。历史发行保留在 GitHub Releases。
