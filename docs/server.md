# 服务端部署与使用

ykt-server 是 ykt_helper 的无界面版本：在 Linux 服务器上常驻运行，通过网页面板管理。浏览器只用于查看和修改设置，关闭网页不影响运行。代码结构与开发说明见 [README.md](../README.md)。

管理员通过 CLI 预创建一个或多个面板账号，网站不支持注册。每个面板账号分别绑定一个雨课堂账号，拥有独立配置、课堂状态和课件库。服务器出口 IP 与日常登录地点不同，可能触发风控；服务端与手机同时在线时可能互相挤下线，建议先观察一两节课。

## 功能

- **登录**：预创建的面板用户名和密码保护；每个面板账号独立扫码登录雨课堂，支持普通、荷塘、长江、黄河四个服务端，重启后自动恢复。
- **课堂**：每 25 秒检查正在上课的课堂，可自动进入并签到、自动位置签到（使用服务端中心坐标）。签到状态上课期间取自签到状态接口，课后取自课堂报告。
- **答题**：固定答案或 OpenAI 兼容 AI；自动提交延迟服从 N(μ, σ²)（默认 μ=65、σ=10 秒），且必定在截止前 5 秒内提交；也可在面板中修改答案后手动提交。题目卡片显示发布与作答时间。
- **课件直播**：面板中实时显示老师当前播放的课件页。
- **课件库 `/ppt`**：本地缓存全部课后课件图片、题干、选项、正确答案、本人答案与得分。

自动化开关默认全部关闭；保存设置后立即作用于正在作答的题目。

## 部署

依赖：Linux x64、nginx、certbot、Dart SDK ≥ 3.8（仅构建时需要）。国内服务器可使用镜像：SDK 从 `storage.flutter-io.cn` 下载，`PUB_HOSTED_URL=https://pub.flutter-io.cn`。用 Python 解压 SDK 会丢失可执行权限，需对 `bin/dart`、`bin/dartvm`、`bin/dartaotruntime`、`bin/utils/*` 补 `chmod +x`。

1. 将本仓库放到 `/opt/ykt-server/src`，构建（先静态检查与测试，再编译）：

   ```sh
   cd /opt/ykt-server/src && sh build.sh build/ykt_server
   install -m 755 build/ykt_server /opt/ykt-server/ykt_server
   ```

2. 创建专用用户、数据目录并预创建面板账号（密码至少 10 位）：

   ```sh
   useradd --system --home /var/lib/ykt-server --shell /usr/sbin/nologin ykt
   install -d -o ykt -g ykt -m 700 /var/lib/ykt-server
   runuser -u ykt -- sh -c 'umask 077; /opt/ykt-server/ykt_server --data /var/lib/ykt-server --user alice --set-password'
   # 如需其他账号，替换 --user 后重复执行；网站没有注册入口
   ```

3. systemd 服务 `/etc/systemd/system/ykt-server.service`：

   ```ini
   [Unit]
   Description=ykt_helper headless panel
   After=network-online.target
   Wants=network-online.target

   [Service]
   User=ykt
   Group=ykt
   UMask=0077
   ExecStart=/opt/ykt-server/ykt_server --data /var/lib/ykt-server --port 8730
   Restart=always
   RestartSec=5
   NoNewPrivileges=true
   ProtectSystem=strict
   ProtectHome=true
   PrivateTmp=true
   ReadWritePaths=/var/lib/ykt-server
   ProtectKernelTunables=true
   ProtectControlGroups=true
   RestrictSUIDSGID=true
   MemoryMax=300M

   [Install]
   WantedBy=multi-user.target
   ```

   `systemctl daemon-reload && systemctl enable --now ykt-server`

4. nginx 反向代理（服务只监听 `127.0.0.1`），再用 `certbot --nginx -d <域名> --redirect` 签发证书：

   ```nginx
   server {
       listen 80;
       listen [::]:80;
       server_name <域名>;
       location / {
           proxy_pass http://127.0.0.1:8730;
           proxy_http_version 1.1;
           proxy_set_header Host $host;
           proxy_set_header X-Real-IP $remote_addr;
           proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
           proxy_set_header X-Forwarded-Proto $scheme;
           client_max_body_size 128k;
       }
   }
   ```

5. 打开 `https://<域名>/`，输入预创建的面板账号和密码 → 选择服务端 → 扫码登录 → 在「自动化设置」中开启需要的功能。

更新时重复第 1 步并 `systemctl restart ykt-server`。重启后各面板账号的雨课堂登录与面板会话都会按原账号恢复，正在上的课会重新进入。新增账号或改密后也需要重启。

## Tongji-Relay 与 sing-box 代理

AI base_url 默认是 `https://agi.tongji.edu.cn/v1`，API key 不预置，由各面板账号在网页中填写。需要经校园网访问时，可以让 **仅 AI 模型列表和答题请求**通过本机 sing-box，再由绑定 openconnect `tun0` 的 `out-tongji` 出站发出；雨课堂请求和题目/课件图片下载不会走这个代理。

以下以本机 Mixed 入口 `127.0.0.1:18081` 为例。该入口只监听回环地址，不应暴露到公网：

```json
{"type":"mixed","tag":"in-ykt-ai","listen":"127.0.0.1","listen_port":18081}
```

在 sing-box `route.rules` 最前面加入：

```json
{"inbound":"in-ykt-ai","outbound":"out-tongji"}
```

`out-tongji` 需绑定 VPN 网卡。域名解析也应通过校园网 DNS，否则可能得到经 VPN 无法访问的地址；DNS 服务器地址以 openconnect 实际下发值为准。例如：

```json
{
  "type": "direct",
  "tag": "out-tongji",
  "bind_interface": "tun0",
  "domain_resolver": {"server": "dns-tongji-vpn", "strategy": "ipv4_only"}
}
```

```json
{
  "type": "udp",
  "tag": "dns-tongji-vpn",
  "server": "202.120.190.208",
  "server_port": 53,
  "detour": "out-tongji"
}
```

修改后先运行 `sing-box check -c /etc/sing-box/config.json`，再 `systemctl reload sing-box`。然后执行 `systemctl edit ykt-server`，写入：

```ini
[Service]
Environment=YKT_AI_PROXY=http://127.0.0.1:18081
```

最后运行 `systemctl restart ykt-server`。不设置 `YKT_AI_PROXY` 时 AI 客户端直连；它目前接受 HTTP 代理地址，不适合把其他业务的全局代理环境变量直接复用到此处。

可用以下命令检查网络链路（未带 API key 时返回“API 密钥不能为空”说明已经到达 Relay）：

```sh
curl -x http://127.0.0.1:18081 https://agi.tongji.edu.cn/v1/models
```

若超时，先检查 `openconnect-tj.service` 是否已连接、`tun0` 是否同时有收发流量，再检查 sing-box 日志中 `in-ykt-ai`、`out-tongji` 和 VPN DNS 解析。

## 日常运维

| 操作 | 命令 |
| --- | --- |
| 状态 / 日志 | `systemctl status ykt-server`，`journalctl -u ykt-server -f` |
| 预创建账号 / 重设面板密码 | 先停止服务，再按部署第 2 步使用 `--user <账号> --set-password`，最后启动；仅该账号已登录浏览器会下线 |
| 手动同步课件 | `/ppt` 页面右上角「立即同步」 |

某个面板账号的雨课堂登录失效时（例如在其他设备退出），服务只清除该账号的雨课堂会话并停止其自动化，面板提示重新扫码；其他面板账号不受影响。目前不会主动推送通知。

## 数据与安全

| 内容 | 位置 / 形式 |
| --- | --- |
| 面板账号与密码 | `/var/lib/ykt-server/accounts.json`，预创建账号仅存 PBKDF2-SHA256 哈希（5 万轮，在独立 isolate 中校验），权限 600 |
| 面板会话 | 同 `accounts.json`，仅存 token 的 SHA-256、绑定的面板账号与过期时间；30 天有效，剩余不足 15 天时访问即续期 |
| 雨课堂 Cookie、AI api_key、设置 | `/var/lib/ykt-server/users/<面板账号>/state.json`，**明文**，属主 `ykt`，权限 600 |
| 课件库 | `/var/lib/ykt-server/users/<面板账号>/ppt/<服务端>_<雨课堂用户ID>/`，按面板账号及雨课堂账号隔离，权限 700 |

- 凭证仅靠文件权限保护，root 或提权者可读取；不要与不可信服务共用服务器。
- 面板：Cookie 为 HttpOnly、Secure、SameSite=Strict；写操作要求 `X-Ykt` 请求头；单 IP 失败 5 次锁定 15 分钟，全局 15 分钟内 30 次失败锁定；严格 CSP，所有页面、接口和课件图片均为 `no-store`。
- 课件库接口与图片均需登录面板；文件名与 ID 经白名单校验。

## 从单账号版本迁移

旧版本无法知道原有数据应归属哪个面板账号，因此不会自动迁移，旧面板会话也会全部失效。先停止服务并备份数据目录，再预创建目标账号。若需要保留旧配置和课件，由管理员明确执行（以下以 `alice` 为例）：

```sh
install -d -o ykt -g ykt -m 700 /var/lib/ykt-server/users/alice
mv /var/lib/ykt-server/state.json /var/lib/ykt-server/users/alice/state.json
mv /var/lib/ykt-server/ppt /var/lib/ykt-server/users/alice/ppt
chown -R ykt:ykt /var/lib/ykt-server/users/alice
```

旧 `state.json` 中不再使用的面板密码和会话字段会被忽略。未迁移的旧文件不要复制到其他账号目录。

## 故障排查

- **页面提示请先退出当前账号再切换服务端**：先在面板「退出账号」。
- **获取模型失败**：AI base_url 默认使用 Tongji-Relay（`https://agi.tongji.edu.cn/v1`），只需填写自己的 api_key，点击「获取模型」并选择模型后「保存设置」；也可改为其他 OpenAI 兼容地址（如 `https://api.deepseek.com`，会自动补 `/v1`）。获取模型使用输入框当前值。
- **签到状态未同步**：上课期间课堂报告不可用属正常，状态以签到状态接口为准，悬停可见来源与查询时间。
- **课件「图片不全」**：雨课堂图片链接约 1 小时过期，下一次同步会补齐。
