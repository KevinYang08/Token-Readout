# Token Readout V1.5 · 词元用量

在 Mac 上查看 DeepSeek Harness、Codex、MiniMax Code 和 Grok 的本机 Token 用量。按日期、模型和项目筛选，查看每日趋势、年度热力图和会话明细。Codex 额度与重置倒计时取决于本地记录。

[下载 Token Readout Trial V1.5（构建 12，约 47 MB）](https://github.com/KevinYang08/Token-Readout/raw/refs/heads/main/Token-Readout-V1.5-trial-12-arm64.zip) · [下载 SHA-256 校验文件](https://github.com/KevinYang08/Token-Readout/raw/refs/heads/main/SHA256SUMS.txt)

[V1.5 对应源码与构建脚本](#从源码构建) · [GNU GPL 第 3 版全文](./LICENSE) · [版权和第三方声明](./NOTICE.md)

适用于 **Apple Silicon Mac（M 系列），macOS 14 及以上**。内置 Node.js 26.13.1，无需另装运行环境。

## V1.5 更新

- **周报**默认显示上一个完整自然周。点「切换本周」查看截至北京时间最近整点的用量，与上周同期对比。点「切换上周」返回。周报可复制或保存为 Markdown。
- **项目和会话**按工作目录自动归类，也可在会话详情里调整所属项目。点击趋势图上的时段或周报中的日期，即可查看对应会话。
- **用量明细**支持按模型、平台、项目或会话查看。平台名称前增加了图标。点击明细可查看详情，有匹配记录时可导出 CSV。
- **参考花费**按所选币种汇总，详情保留原币金额和汇率。新增数据完整性说明，改进 Codex 重复记录核对、MiniMax 快照读取和 Grok 调用次数统计。

## 安装与升级

> 试用版使用本地签名，尚未通过 Apple 公证。macOS 可能阻止首次启动。遇到安全警告请停止安装并反馈提示，保留系统安全设置。

1. 下载 ZIP 与校验文件。在两份文件所在目录运行 `shasum -a 256 -c SHA256SUMS.txt`，确认显示 `OK`。
2. 更新前退出旧试用版并保留副本。解压后将完整的 `Token Readout Trial.app` 拖入「应用程序」并打开。沿用原试用版偏好，已保存的单位和自定义颜色优先。
3. 在「设置」中选择采集平台、数字单位和自动刷新间隔。按 `⌘R` 增量刷新，按 `⇧⌘R` 全量刷新。今天没有记录时，可选「全部」查看历史。

## 数据与隐私

应用只读访问当前用户的本机用量日志，设置保存在本机。无需 API 密钥或辅助功能权限。统计按北京时间分组，参考花费为估算值，实际金额以平台账单为准。

CSV 和 Markdown 导出会省略会话名、备注和目录，并用短编号标识项目。文件仍包含平台、模型和用量等信息，分享前请检查。

应用不上传对话或用量。自动更新汇率默认关闭，开启后会向 Coinbase 查询公开汇率，请求中不包含本机用量或对话。Node.js 许可随应用提供。

## 从源码构建

本仓库提供 V1.5（构建 12）的对应源码。应用界面和用量统计入口在 [App](./App)，平台读取器在 [Adapters](./Adapters)，通用数据处理在 [Core](./Core)。[Distribution](./Distribution) 包含构建脚本、打包脚本和离线验收脚本。

在 Apple Silicon Mac 上安装带 Swift 编译器的 Xcode 命令行工具和 Python 3。发布时使用 Swift 6.4.4 和 Python 3.9.6。下载本仓库的完整副本后，在仓库根目录运行以下命令。

```sh
shasum -a 256 -c SHA256SUMS.txt
python3 -B Distribution/build.py
"build/Token Readout Trial.app/Contents/Helpers/node" Distribution/verify.mjs
```

默认构建从同目录的试用 ZIP 中读取 Node.js 和许可文件，校验摘要后使用。脚本从 PNG 生成图标，用 Swift 编译应用，并在本机签名。输出位于 `build/Token Readout Trial.app`。验收脚本在临时目录生成模拟数据，覆盖 10 个场景。

也可以单独下载 [Node.js 26.13.1 的 macOS arm64 压缩包](https://nodejs.org/dist/v26.13.1/node-v26.13.1-darwin-arm64.tar.gz)，用以下命令直接构建，无需试用 ZIP。

```sh
python3 -B Distribution/build.py ./node-v26.13.1-darwin-arm64.tar.gz
```

如需打包，构建后运行 `python3 -B Distribution/pack.py`。脚本检查签名、文件清单和解压结果，并运行离线验收。新包包含 LICENSE 和 NOTICE.md，输出到 `build/V1.5/`。若该目录已存在，请先移走之前的产物。

## 开源许可

Token Readout V1.5 的原创代码采用 **GNU General Public License v3.0 only**（`GPL-3.0-only`），仅限第 3 版。完整条款见 [LICENSE](./LICENSE)。程序按许可条款提供，不附带担保。Node.js 和第三方标识见 [NOTICE.md](./NOTICE.md)。

本页保留最初发布的 V1.5 试用 ZIP 及校验值。下载原包时请一并保存 [LICENSE](./LICENSE) 和 [NOTICE.md](./NOTICE.md)。如需获取与某个版本匹配的源码，可在该版本的开源提交中选择 **Code → Download ZIP**。
