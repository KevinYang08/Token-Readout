# Token Readout V1.1 · 词元用量

在 Mac 上查看 DeepSeek Harness、Codex 和 MiniMax Code 的本机 Token 用量。可以按日期和模型筛选，查看输入与输出、模型占比、用量趋势和年度热力图。Codex 额度和重置倒计时取决于本机日志是否提供相关记录。

## V1.1 更新

修复了退出后数字单位可能恢复为默认值的问题。选择「万 / 亿」或「K / M」后，总览、趋势图和模型明细会同步切换。重新打开同一试用版时会沿用上次选择。升级会保留 V1.0 试用版已保存的设置。

## 下载与安装

[下载 Token Readout Trial V1.1（构建 9，约 45 MB）](https://github.com/KevinYang08/Token-Readout/raw/refs/heads/main/Token-Readout-V1.1-trial-9-arm64.zip) · [SHA-256 校验值](./SHA256SUMS.txt)

适用于 **Apple Silicon Mac（M 系列），macOS 14 及以上**。已内置 Node.js 26.13.1，无需自行安装运行环境。

> 这是小范围试用版，使用本地签名，尚未通过 Apple 公证。macOS 可能阻止首次启动。请核对文件来源和校验值，遇到安全警告请停止安装并反馈提示。无需关闭系统安全检查。

1. 下载上方 ZIP。若进入 GitHub 的文件页面，点击 **Download raw file**。
2. 解压后，将完整的 `Token Readout Trial.app` 拖入「应用程序」并打开。
3. 选择一个平台查看用量。在「设置」里可以选择数字单位、启用平台和设置自动刷新间隔。按 `⌘R` 手动刷新。
4. 今天没有日志时，试试「全部」查看历史。计数按北京时间分组，参考成本仅为估算。

## 隐私与更新

应用只读访问当前用户的本地用量记录，不上传聊天记录，无需 API 密钥、辅助功能或完全磁盘访问。试用版独立保存偏好。更新时退出应用，保留旧版副本，再用同名新版本替换。Node.js 许可随应用提供。

如需验证下载，在 ZIP 和校验文件所在目录运行 `shasum -a 256 -c SHA256SUMS.txt`，应显示 `OK`。
