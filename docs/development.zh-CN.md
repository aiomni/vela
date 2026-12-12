# 构建与开发

[返回快速指南](../README.zh-CN.md) · [English](development.md)

除非步骤另有说明，命令均从仓库根目录运行。下载应用直接使用时，无需安装开发工具。

## 环境要求

- macOS 26 或更高版本，以及 Swift 6 工具链／Xcode 命令行工具。
- 首次解析固定版本的 Swift Package Manager 依赖需要网络。
- 可使用的应用包需要固定代码签名证书。构建脚本优先读取 `SIGNING_IDENTITY`，其次读取 `.signing-identity.local`；不会回退到临时签名。
- 网页单元测试需要 Node.js，翻译检查与浏览器模拟服务需要 Python 3。
- 已使用 Swift 6.2.1 和 macOS 26.1 SDK 通过全量 Swift 测试。TouchLab 在运行时检查 macOS 27 专有的触控滚动属性。

## 构建和运行

```sh
swift package resolve
./scripts/build-app.sh release Vela
open dist/Vela.app
```

应用包内包含原生控制端：

```text
Vela.app/Contents/Applications/VelaConnect.app
```

也可从 **设置 → 远程 → 原生控制端…**（英文为 **Open Vela Connect…**） 打开。打包脚本会签署并验证主应用、控制端及其 WebRTC framework，不执行 Apple 公证，也不自动替换 `/Applications` 中已安装的版本。

从已签名的应用包生成磁盘映像：

```sh
./scripts/create-dmg.sh dist/Vela.app dist/Vela.dmg
```

打开 DMG，将 Vela 拖入 Applications 即可安装。磁盘映像会保留应用原有的签名。

## 自动发布

[PR 验证工作流](../.github/workflows/validate.yml) 仅使用仓库读取权限，运行 Swift、Node.js 网页客户端、Python 和自托管信令测试，并构建官网。信令仅进行本地部署预演。

版本标签通过 `VELA_RELEASE_TAG` 传入打包脚本，必须匹配 `VELA_VERSION`。脚本在签名前将完整标签和渠道写入两个应用的 `VelaReleaseTag` 和 `VelaReleaseChannel`，短版本号保留三段数字。可在本地检查两个应用的版本和构建号。

```sh
VELA_VERSION=1.2.3 VELA_BUILD_NUMBER=456 VELA_RELEASE_TAG=v1.2.3-rc.1 ./scripts/build-app.sh release Vela --offline-check
```

[Release 工作流](../.github/workflows/release.yml) 仅在推送 `v*` 版本标签时自动构建并发布，更新 `main` 不会触发构建或生成产物。也可在 Actions 手动运行，必须填写已有版本标签；勾选 `publish` 才会发布该标签的 Release。

```sh
git tag v1.2.3
git push origin v1.2.3
```

工作流校验版本，运行 Swift、Python、Node 测试，在官方 [Xcode 27 arm64 环境](https://github.blog/changelog/2026-10-15-xcode-27-runner-image-generally-available/) 构建主应用和 Vela Connect，并将 DMG、ZIP 和 SHA-256 校验文件上传到 Actions 和 GitHub Releases。标签版本会写入两个应用；`v1.2.3-beta.1` 等标签生成预发布版本。不需要个人 GitHub Token，也不会创建、移动标签或覆盖已有 Release。

未配置签名时生成明确标记为 `unsigned` 的测试包。需要固定证书签名时，在仓库 **Settings → Secrets and variables → Actions** 配置全部三个 Secrets：

| Secret | 内容 |
| --- | --- |
| `MACOS_CERTIFICATE_P12_BASE64` | 含签名证书及私钥的 P12 文件，经 Base64 编码后的内容 |
| `MACOS_CERTIFICATE_PASSWORD` | P12 导出密码 |
| `MACOS_SIGNING_IDENTITY` | 证书 SHA-1 或签名身份名称 |

证书仅导入临时钥匙串，打包后删除。签名配置不完整或签名失败时直接终止，不会回退到临时签名。持续使用同一证书有助于保留更新后的系统权限。目前 CI 构建仅支持 Apple Silicon，未执行 Apple 公证；不会自动上传本机证书或私钥。

仅编译或检查未签名包结构：

```sh
swift build -c debug
./scripts/build-app.sh release Vela --offline-check
```

未指定版本参数时，两个应用使用相同的本地版本和构建号，当前为 `1.0.0 (2)`。未签名结构检查包位于 `.build/offline-bundle/Vela.app`。可用 `VELA_OUTPUT_DIR` 指定签名构建的输出目录。

## 官网开发

产品官网位于 `website/`，使用 Rspack、xsolid 和 Node.js 24。

```sh
cd website
npm ci
npm run dev
```

本地预览地址为 `http://127.0.0.1:4173`。`npm test` 检查发布包选择，`npm run build` 生成 `website/dist/`。[Pages 工作流](../.github/workflows/pages.yml) 部署 `main` 上的官网变更。下载按钮按三段数字比较查询结果中的正式版，只选择已上传且符合要求的 Apple 芯片签名 DMG。查询失败或候选版本较低时保留站点内置版本。

## 开发与检查

```sh
swift test
node --test Tests/WebClient/*.test.cjs
python3 scripts/check-localization.py
python3 scripts/check-companion.py
python3 -m unittest discover -s Tests/Release -p 'test_*.py'
python3 -m unittest discover -s Tests/TouchLab -p 'test_*.py'
.build/debug/VelaConnect --viewport-test
.build/debug/Vela --check-settings-controls
.build/debug/Vela --watch-policy-test
.build/debug/Vela --self-test
```

请在独立的可见桌面会话运行 `--self-test`。原生自检会短暂创建真实电源断言与测试窗口，并在结束后释放，使用隔离的偏好和远控设置。实时 Metal 检查需要可见桌面；窗口被遮挡时，会明确报告未能判定。

无需改变真实桌面状态的浏览器模拟测试：

```sh
python3 Tests/WebClient/mock-server.py --port 8769
```

在全新浏览器上下文打开 `http://127.0.0.1:8769`，分别加载 `/language-tests.js`、`/session-tests.js`、`/touch-tests.js`，调用 `runLocalizationChecks()`、`runPrivateSessionChecks()`、`runTouchChecks()`。语言检查应在全新页面首先运行。这些模拟会替换 WebRTC 与 API 调用，不会控制真实 Mac。

另开全新浏览器上下文，先运行语言检查，再加载 `/reconnect-tests.js` 并调用 `await runReconnectChecks()`。重连检查结束时会退出模拟会话。

英文 [AGENTS.md](../AGENTS.md) 说明架构、翻译约定和开发流程；[TESTING.txt](../TESTING.txt) 说明额外测试与现场操作边界。

## 兼容性与当前限制

- Vela 保留原有 `app.aiomni.awakepet` 和 `app.aiomni.awakepet.remoteviewer` bundle ID，以维持签名身份和系统权限。应使用同一签名证书；改变安装路径仍可能触发系统重新批准。
- 已有 `~/Library/Application Support/AwakePet/RemoteControl` 数据会原地复用，包括证书和运行锁。全新安装使用 `~/Library/Application Support/Vela/RemoteControl`。更名本身不会重置密码或重新生成证书。
- 尚不包含音频、文件传输、剪贴板同步或登录前访问。远控本身不阻止合盖睡眠。
- 保留原有桌宠造型、全部表情与动画序列。运行 `python3 scripts/check-companion.py` 可检查资源完整性。素材来源及上游使用限制记录在应用包随附的 [ThirdPartyNotices.txt](../Resources/ThirdPartyNotices.txt) 中；Vela 不会为这些素材重新授权。
- `Design/` 中的旧文档保留历史开发与验收记录，可能出现旧产品名与已被替代的行为描述。
