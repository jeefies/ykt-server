# ykt_server

ykt_helper 的无界面服务端：预创建面板账号、独立课堂状态、常驻运行。部署、使用、运维与安全说明见 [docs/server.md](docs/server.md)。

每个面板账号拥有独立的雨课堂登录、设置、课堂状态和课件库。账号由管理员通过 CLI 预创建，网站不支持注册。

## 结构

`lib/core/` 包含从 ykt_helper App 复用的、不依赖 Flutter 的协议代码（`data`、`domain`、`services/ai_answer.dart`、`services/ai_request_scheduler.dart`），使本仓库可以独立构建与测试。

| 文件 | 职责 |
| --- | --- |
| `bin/ykt_server.dart` | 入口；`--data`、`--port`、`--user`、`--set-password`；启动全部账号的引擎 |
| `lib/accounts.dart` | `accounts.json` 预创建账号、密码哈希和账号绑定会话 |
| `lib/engine.dart` | 登录、轮询、课堂事件、签到、自动答题与提交、课件直播状态 |
| `lib/library.dart` | 课件库同步与本地缓存 |
| `lib/store.dart` | 每个面板账号独立的 `state.json` 业务配置持久化 |
| `lib/web.dart` | 仅监听回环地址的 HTTP 服务、鉴权与账号路由 |
| `lib/panel.dart`、`lib/ppt_page.dart` | 面板与课件库前端（OneDark 配色，Material 风格，无外部资源） |

## 预创建账号与启动

```sh
dart run bin/ykt_server.dart --data <数据目录> --user alice --set-password
dart run bin/ykt_server.dart --data <数据目录> --port 8730
```

重复执行 `--user <账号> --set-password` 可修改该账号密码，只使该账号的面板会话失效。新增账号或改密后需重启服务；没有网页注册接口。

## 接口

除 `/`、`/ppt`、静态资源、`/api/auth/login`、`/api/auth/status` 外均需面板会话；非 GET 请求需 `X-Ykt: 1`。登录请求体为 `{"username":"alice","password":"..."}`，服务端根据会话绑定账号，业务请求不传递账号 ID。

| 方法与路径 | 说明 |
| --- | --- |
| `POST /api/auth/login`、`/api/auth/logout` | 面板登录 / 退出 |
| `GET /api/state` | 当前面板账号的雨课堂账号、课堂、题目、课件直播、设置、日志 |
| `POST /api/server`、`/api/qr/start`、`/api/qr/cancel`、`/api/logout`、`/api/refresh` | 当前面板账号的雨课堂操作 |
| `PUT /api/settings`、`POST /api/ai/models` | 当前账号的设置与模型列表 |
| `POST /api/rooms/<课堂>/enter`、`/location`、`/questions/<题目>/answer`、`/submit` | 当前账号的课堂操作 |
| `GET /api/ppt`、`/api/ppt/decks/<课件>`、`/ppt/img/<课件>/<文件>`，`POST /api/ppt/sync` | 当前账号的课件库 |

## Tongji-Relay 与代理

AI base_url 默认为 `https://agi.tongji.edu.cn/v1`，API key 由各面板账号自行填写。服务器若需经本机 sing-box / openconnect 访问校园网，可设置 `YKT_AI_PROXY=http://127.0.0.1:18081`；仅 AI 的 `/models` 和 `/chat/completions` 请求走代理，雨课堂与图片下载仍直连。详见 [docs/server.md](docs/server.md)。

## 构建与测试

```sh
PUB_HOSTED_URL=https://pub.flutter-io.cn sh build.sh build/ykt_server   # analyze → test → compile
```

测试使用继承 `RainApi` 的模拟接口、模拟 WebSocket 和本地模拟 AI 服务，不访问真实雨课堂。覆盖课堂事件与答题时机、随机延迟分布、签到状态、AI 解析与重试、课件库同步与路径校验、多面板账号隔离、CSRF、限流和会话持久化。
