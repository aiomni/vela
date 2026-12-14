# 自部署 Vela 外网连接

只需部署者有 Cloudflare 账号。主机与控制端都主动向外连接。首次在局域网配对，之后在外面打开 Vela Connect，点击已保存的 Mac 即可。Worker 和 Durable Object 托管信令，Cloudflare Realtime TURN 提供中继。[English instructions](README.md)

## 部署

1. 把本目录单独复制到部署电脑。安装 Node.js（22.23+、24.22+ 或 26.12+，对应主版本）和 Python 3.9+。在 Cloudflare 账号设置 workers.dev 子域，在 Realtime TURN 创建密钥，保存 key ID 和该密钥对应的 API token。
2. 在本目录执行以下命令。配置脚本会提示输入 TURN 凭据，并在仓库之外生成仅当前用户可读写的密钥文件。请私下备份；重复部署使用原文件。

   ```sh
   npm ci
   npm test
   npx cf auth login
   python3 setup-secrets.py ~/.config/vela-cloudflare/secrets.json
   npm run deploy -- --dry-run
   npm run deploy -- --secrets-file "$HOME/.config/vela-cloudflare/secrets.json"
   ```

3. 访问 `https://vela-signaling.<你的子域>.workers.dev/version`，确认返回版本 `1.0.0` 和协议版本 `1`。在本地生成一次性主机注册码：

   ```sh
   python3 -c 'import json,sys; print(json.load(sys.stdin)["ENROLLMENT_SECRET"])' < ~/.config/vela-cloudflare/secrets.json | node enroll.js
   ```

4. 在家里的 Mac 打开 Vela 的「设置 → 远程」，开启远程控制、配置认证并授予系统所需权限。点击「配置云服务…」，填写 HTTPS 服务地址和注册码。等到显示「云服务在线」，点击「测试 TURN」验证这台 Mac 能获取中继地址。
5. 两台 Mac 在同一局域网时，用 Vela Connect 按原方式连接，核对证书指纹并完成密码验证。在连接期间，主机点击「允许配对一分钟」，控制端点击「会话设置 → 配对以供外网连接」。设备授权存入钥匙串，有效期 30 天。当前版本每个控制端保存一台主机，每台主机授权一个外网控制端。
6. 断开局域网会话，切到手机热点或其他外网，点击「连接到〈主机名〉」。可直连时显示「已直连」，需要中继时显示「已通过 TURN 连接」。主机必须已唤醒且 Vela 正在运行。

## 验收与维护

- 在热点下验证屏幕显示、键鼠操作和断线重连。要强制测试 TURN，先退出 Vela Connect，再运行 `open /Applications/Vela.app/Contents/Applications/VelaConnect.app --args --cloud-relay-test`（按实际安装路径调整），点击已配对主机，并核对 Cloudflare Realtime 用量。正常启动会恢复自动选路。
- 主机的「断开所有会话」同时撤销记住的设备授权。「移除云连接…」会停止外网接入并删除本机注册凭据。重新启用时生成新的注册码。卸载云服务前先在主机移除连接，再在自己的账号撤销 TURN 密钥并移除 Worker 和命名空间。
- 升级时保留原 Worker 名称、Durable Object 类名、绑定和密钥，重复测试、预演和部署。版本在 package.json，SQLite 迁移在 migrations/。本机测试使用临时注册及模拟 TURN 服务；真实中继验收需要自己的 Cloudflare 账号。
