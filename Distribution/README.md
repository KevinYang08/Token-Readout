# 从源码构建 Token Readout Trial

[返回首页](../README.md) · V1.6（构建 13） · Apple Silicon · macOS 14 及以上

准备一台装有 Swift 编译器和 Python 3 的 Mac。本次发布使用 Swift 6.4.4 和 Python 3.9.6。以下命令都在仓库根目录运行。

## 构建并检查

下载完整仓库，让试用 ZIP、校验文件和源码来自同一提交。先核对 ZIP，结果为 `OK` 后继续。

```sh
shasum -a 256 -c SHA256SUMS.txt
python3 -B Distribution/build.py
"build/Token Readout Trial.app/Contents/Helpers/node" Distribution/verify.mjs
```

构建脚本从试用 ZIP 中提取 Node.js 26.13.1 和对应许可，分别核对摘要，并保留运行库原签名。应用图标由 PNG 生成，应用在本机编译并签名。产物位于 `build/Token Readout Trial.app`。

离线验收在临时目录写入模拟数据，覆盖四个平台、空目录、重复刷新和历史日志去重等 10 个场景。成功时最后一行显示「全部通过 10」。跨设备安装请参考[另一台 Mac 验收清单](./另一台Mac验收.md)。

## 使用独立的 Node.js 运行库

没有试用 ZIP 时，可以使用 [Node.js 26.13.1 的 macOS arm64 压缩包](https://nodejs.org/dist/v26.13.1/node-v26.13.1-darwin-arm64.tar.gz)。将文件放在仓库根目录，执行以下命令，再运行上面的验收脚本。

```sh
python3 -B Distribution/build.py ./node-v26.13.1-darwin-arm64.tar.gz
```

## 生成试用包

```sh
python3 -B Distribution/pack.py
```

脚本核对文件清单、签名、许可及解压结果，并在解压副本上运行离线验收。输出目录为 `build/V1.6/`。为保留已有产物，脚本遇到同名目录会停止。ZIP 内含应用、安装说明、LICENSE 和 NOTICE.md。
