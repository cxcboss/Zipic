# Zipic 发布流程

版本的唯一来源为仓库根目录 `VERSION`。在提交、打包及创建发布前核对该版本与 tag 一致。

1. `swift test`，检查所有核心与界面状态回归。
2. `./build_app.sh`，输出 `dist/Zipic.app`、`dist/Zipic-arm64.zip` 和对应 SHA-256。
3. 执行 `./scripts/verify_release.sh`，也可手动解压并验证实际交付的安装包：

```bash
(cd dist && shasum -a 256 -c Zipic-arm64.zip.sha256)
TMP_DIR=$(mktemp -d)
ditto -x -k dist/Zipic-arm64.zip "$TMP_DIR"
codesign --verify --deep --strict "$TMP_DIR/Zipic.app"
plutil -p "$TMP_DIR/Zipic.app/Contents/Info.plist"
file "$TMP_DIR/Zipic.app/Contents/MacOS/Zipic"
```

4. 只提交源码、测试与文档；不要把新构建包写入 Git 历史。
5. 发布对应的 GitHub Release，把验证过的 ZIP 和 SHA-256 附件上传，再核对公开 release、资产及版本一致。

签名仍为 ad-hoc，本项目无 Developer ID 公证凭据；Apple Silicon macOS 14+ 可用性应在兼容设备测试。历史发行保留在 GitHub Releases。
