# MeloX Desktop 发布

本 fork 只构建 macOS。保留 `MeloX Desktop` scheme，Apple Silicon 与 Intel 分别生成 DMG。

## 更新日志

`RELEASE_NOTES.md` 只保留 `## macOS`，下设 `### 简体中文` 和 `### English`。两种语言必须非空，条数及顺序对应。构建将其生成为应用内使用的 `ReleaseNotes.json`（schema 3）及双语 `ReleaseNotes.md`。

## 构建与标签

- 分支推送、Pull Request 和手动运行：执行核心检查并上传 DMG 构建产物。
- `v<major>.<minor>.<patch>_mac` 标签：例如 `v0.5.0_mac`，构建成功后在本 fork 创建 GitHub Release。
- 不构建 IPA、Watch 或 Widget；不自动发送 Telegram 消息，也不使用上游的官网或网盘发布入口。

```sh
bash build_macos_dmg.sh
```

该脚本创建 Apple Silicon 和 Intel 两份 DMG。CI 使用临时签名，不代表通过 Apple 公证。正式 Developer ID 签名、公证与 Gatekeeper 验证使用 [macOS 发布工具](../Tools/MacRelease/README.md)，凭据不进入仓库。

## 应用更新来源

应用更新检查指向 [Ultraw/MeloX](https://github.com/Ultraw/MeloX/releases)，识别 `_mac` 标签，不使用上游的发布包替换本 fork。
