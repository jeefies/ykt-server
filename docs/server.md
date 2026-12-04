# 服务端部署与使用

ykt-server 是 ykt_helper 的无界面版本：在 Linux 服务器上常驻运行，单账号，通过网页面板管理。浏览器只用于查看和修改设置，关闭网页不影响运行。代码结构与开发说明见 [README.md](../README.md)。

仅供本人账号使用。服务器出口 IP 与日常登录地点不同，可能触发风控；服务端与手机同时在线时可能互相挤下线，建议先观察一两节课。

## 功能

- **登录**：面板密码保护；雨课堂扫码登录，支持普通、荷塘、长江、黄河四个服务端，重启后自动恢复。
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

2. 创建专用用户、数据目录并设置面板密码（至少 10 位）：

   ```sh
   useradd --system --home /var/lib/ykt-server --shell /usr/sbin/nologin ykt
   install -d -o ykt -g ykt -m 700 /var/lib/ykt-server
   runuser -u ykt -- sh -c 'umask 077; /opt/ykt-server/ykt_server --data /var/lib/ykt-server --set-password'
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

5. 打开 `https://<域名>/`，输入面板密码 → 选择服务端 → 扫码登录 → 在「自动化设置」中开启需要的功能。

更新时重复第 1 步并 `systemctl restart ykt-server`。重启后雨课堂登录与面板会话都会恢复，正在上的课会重新进入。

## 日常运维

| 操作 | 命令 |
| --- | --- |
| 状态 / 日志 | `systemctl status ykt-server`，`journalctl -u ykt-server -f` |
| 重设面板密码 | 同部署第 2 步的 `--set-password`，然后重启；所有已登录浏览器会下线 |
| 手动同步课件 | `/ppt` 页面右上角「立即同步」 |

唯一需要人工处理的情况是雨课堂登录失效（例如在其他设备退出）。此时服务清除会话、停止自动化，面板提示重新扫码；目前不会主动推送通知。

## 数据与安全

| 内容 | 位置 / 形式 |
| --- | --- |
| 雨课堂 Cookie、AI api_key、设置 | `/var/lib/ykt-server/state.json`，**明文**，属主 `ykt`，权限 600 |
| 面板密码 | 同上，仅存 PBKDF2-SHA256 哈希（5 万轮，在独立 isolate 中校验） |
| 面板会话 | 同上，仅存 token 的 SHA-256；30 天有效，剩余不足 15 天时访问即续期 |
| 课件库 | `/var/lib/ykt-server/ppt/<服务端>_<用户ID>/`，按账号隔离，权限 700 |

- 凭证仅靠文件权限保护，root 或提权者可读取；不要与不可信服务共用服务器。
- 面板：Cookie 为 HttpOnly、Secure、SameSite=Strict；写操作要求 `X-Ykt` 请求头；单 IP 失败 5 次锁定 15 分钟，全局 15 分钟内 30 次失败锁定；严格 CSP，所有页面和接口 `no-store`（课件图片除外，为 private 缓存）。
- 课件库接口与图片均需登录面板；文件名与 ID 经白名单校验。

## 故障排查

- **页面提示请先退出当前账号再切换服务端**：先在面板「退出账号」。
- **获取模型失败**：检查 base_url（如 `https://api.deepseek.com`，会自动补 `/v1`）与 api_key；获取模型使用输入框当前值，选中后需「保存设置」。
- **签到状态未同步**：上课期间课堂报告不可用属正常，状态以签到状态接口为准，悬停可见来源与查询时间。
- **课件「图片不全」**：雨课堂图片链接约 1 小时过期，下一次同步会补齐。
