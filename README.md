# ykt_server

ykt_helper 的无界面服务端：单账号、网页面板、常驻运行。部署、使用、运维与安全说明见 [docs/server.md](docs/server.md)。

## 结构

`lib/core/` 包含从 ykt_helper App 复用的、不依赖 Flutter 的协议代码（`data`、`domain`、`services/ai_answer.dart`、`services/ai_request_scheduler.dart`），使本仓库可以独立构建与测试。

| 文件 | 职责 |
| --- | --- |
| `bin/ykt_server.dart` | 入口；`--data`、`--port`、`--set-password`；`runZonedGuarded` 兜底未处理的异步错误 |
| `lib/engine.dart` | 登录、轮询、课堂事件、签到、自动答题与提交、课件直播状态 |
| `lib/library.dart` | 课件库同步与本地缓存 |
| `lib/store.dart` | `state.json` 持久化、密码哈希、会话 |
| `lib/web.dart` | 仅监听回环地址的 HTTP 服务与鉴权 |
| `lib/panel.dart`、`lib/ppt_page.dart` | 面板与课件库前端（OneDark 配色，Material 风格，无外部资源） |

## 接口

除 `/`、`/ppt`、静态资源、`/api/auth/login`、`/api/auth/status` 外均需面板会话；非 GET 请求需 `X-Ykt: 1`。

| 方法与路径 | 说明 |
| --- | --- |
| `POST /api/auth/login`、`/api/auth/logout` | 面板登录 / 退出 |
| `GET /api/state` | 账号、课堂、题目、课件直播、设置、日志 |
| `POST /api/server`、`/api/qr/start`、`/api/qr/cancel`、`/api/logout`、`/api/refresh` | 账号操作 |
| `PUT /api/settings`、`POST /api/ai/models` | 设置与模型列表 |
| `POST /api/rooms/<课堂>/enter`、`/location`、`/questions/<题目>/answer`、`/submit` | 课堂操作 |
| `GET /api/ppt`、`/api/ppt/decks/<课件>`、`/ppt/img/<课件>/<文件>`，`POST /api/ppt/sync` | 课件库 |

## 构建与测试

```sh
PUB_HOSTED_URL=https://pub.flutter-io.cn sh build.sh build/ykt_server   # analyze → test → compile
```

测试使用继承 `RainApi` 的模拟接口、模拟 WebSocket 和本地模拟 AI 服务，不访问真实雨课堂。共 90 项，覆盖课堂事件与答题时机、随机延迟分布、签到状态、AI 解析与重试、课件库同步与路径校验、面板鉴权、CSRF、限流和会话持久化。
