# AGENTS.md

本文件面向首次接触本仓库的 AI 编码代理，概述实际代码结构、运行方式、约束与验证方法。部署细节以 `docs/server.md` 为准，接口清单另见 `README.md`。

## 项目概览

- `ykt_server` 是 `ykt_helper` 的无界面服务端：支持多个管理员预创建的面板账号，每个面板账号独立绑定一个雨课堂账号，配置、课堂状态与课件库互相隔离。浏览器只负责查看和操作，关闭页面不会停止课堂自动化。
- 当前版本为 `1.2.0`（`AppInfo` 中 build 为 `23`），使用 GPL-3.0 许可证。
- 这是独立 Dart 应用，不依赖 Flutter。SDK 要求为 `>=3.8.0 <4.0.0`，最终通过 `dart compile exe` 编译为单个可执行文件。
- 默认数据目录为 `/var/lib/ykt-server`，HTTP 仅监听 `127.0.0.1`，默认端口为 `8730`。公网访问由文档中的 nginx + HTTPS 反向代理提供。
- 自动进入课堂、自动位置签到、自动答题、自动提交默认全部关闭。主要外部系统为雨课堂 HTTPS/WSS 服务、OpenAI 兼容 AI 接口，以及用于图片上传的七牛接口。

## 技术栈与依赖

`pubspec.yaml` 是唯一依赖配置；仓库没有 `pubspec.lock`，也没有 Flutter、Docker、CI 或 `analysis_options.yaml` 配置。

- 网络与协议：`dio`、`cookie_jar`、`dio_cookie_manager`
- 数据与安全：`crypto`
- HTML/二维码：`html` 精确固定为 `0.15.5`、`qr`
- 测试：`test`
- 前端不是独立框架项目：`lib/panel.dart` 和 `lib/ppt_page.dart` 内嵌完整 HTML/CSS/JavaScript，OneDark 配色、Material 风格，不加载外部前端资源。
- 持久化使用本地 JSON 与文件缓存，不使用数据库。

## 目录与模块分工

| 路径 | 职责 |
| --- | --- |
| `bin/ykt_server.dart` | 进程入口；解析 `--data`、`--port`、`--user`、`--set-password`；启动和关闭全部账号引擎；`runZonedGuarded` 输出未处理异步错误 |
| `lib/accounts.dart` | `Accounts`：`accounts.json` 预创建账号、PBKDF2 密码哈希、账号绑定的面板会话及串行写入 |
| `lib/engine.dart` | 核心 `Engine`、`LiveRoom`、`QuestionState`；账号生命周期、课堂轮询、事件处理、签到、答题与提交、直播课件、设置和日志 |
| `lib/core/data/rain_api.dart` | `RainApi`：雨课堂 HTTP 协议、Cookie、扫码登录、课程/课堂/课件/题目/提交/签到及图片上传 |
| `lib/core/data/live_connection.dart` | `LiveConnection`：每个课堂一条认证 WSS，处理心跳、二进制/文本 JSON 和指数退避重连 |
| `lib/core/domain/models.dart` | 领域模型、设置、`ApiFailure`，以及宽松的外部 JSON 边界规范化 |
| `lib/core/domain/rain_server.dart` | 普通、荷塘、长江、黄河四个雨课堂部署及 HTTPS/WSS 地址 |
| `lib/core/domain/app_info.dart` | 版本、原项目与许可证元数据 |
| `lib/core/services/ai_answer.dart` | OpenAI 兼容 `/models`、`/chat/completions`，可选 `YKT_AI_PROXY` HTTP 代理，提示词、图片附件和严格答案解析 |
| `lib/core/services/ai_request_scheduler.dart` | 可复用的进程级 FIFO AI 调度器；当前无界面 `Engine` 不通过它发起生成请求 |
| `lib/library.dart` | `Library`：课程、课堂、课件索引及图片/答题结果缓存，周期与增量同步 |
| `lib/store.dart` | `Store`：每个面板账号独立的 `state.json`、雨课堂 Cookie、设置和串行写入 |
| `lib/web.dart` | `WebServer`：回环 HTTP、账号密码鉴权、会话到 Engine 的路由、CSRF、限流、安全响应头和图片服务 |
| `lib/panel.dart` | 主面板页面；每 2 秒轮询 `/api/state` |
| `lib/ppt_page.dart` | `/ppt` 课件库页面；同步期间每 3 秒轮询 |
| `test/fakes.dart` | `FakeApi`、`FakeConnection`、`Harness`、固定测试数据和条件等待工具 |
| `test/*_test.dart` | 账号存储、引擎、课件库、Web 服务测试 |
| `build.sh` | 依赖获取 → 静态检查 → 全部测试 → 编译 |
| `docs/server.md` | Linux 生产部署、systemd、nginx、运维与安全说明 |

`lib/core/` 是从原 App 复用的无 Flutter 协议代码；修改这里时应保留其独立构建能力，不要引入 Flutter 依赖。

## 启动与运行架构

1. 入口创建数据目录并加载 `accounts.json`；没有预创建账号时拒绝正常启动。账号只能通过 `--user <账号> --set-password` 离线创建/改密，无网页注册或热加载。
2. 为每个面板账号创建独立 `Store(users/<账号>)` 和唯一 `Engine` 并启动。每个 `Engine.start()` 恢复自己的设置、服务端和雨课堂 Cookie，获取账号资料并打开该面板账号专属课件库。
3. 生产设置下，直播课堂立即刷新并每 25 秒刷新；`_refreshing` 防止轮询重叠。
4. 开启 `autoEnter` 后，未进入的直播课堂通过 `checkin()` 进入；`_entering` 防止并发重复签到。
5. 每个 `LiveRoom` 建立一条 `LiveConnection`。同一房间事件经 `room.queue` 串行处理，并校验课堂 ID；单个事件失败会记录日志，不阻断后续事件。
6. 课件事件加载幻灯片与题目；题目发布时间、截止时间、答案准备和自动提交由 `QuestionState` 及定时器管理。
7. 退出登录、会话代次和连接 epoch 用于丢弃旧账号/旧连接的迟到异步结果。刷新遇到雨课堂 401 会退出账号并要求重新扫码，普通网络错误不会清除账号。
8. 课件库在启动约 20 秒后开始同步，之后每 6 小时同步；课堂结束约 3 分钟后也会安排同步。同步目录按 `<面板账号>/<服务端>_<雨课堂用户ID>` 隔离。
9. `WebServer` 最后启动，根据会话中的账号 ID 路由到对应 Engine；业务请求不信任客户端另传的账号。SIGTERM/SIGINT 先关闭 HTTP，再释放全部引擎后退出。

WebSocket 每 25 秒发送 ping，每 30 秒发送应用层 `xintiao`；重连延迟约为 1、2、4、8、16、30 秒封顶，有效 `hello` 后重置退避。

## 关键业务约束

### 答题与计时

- 固定答案默认：单选 `A`，多选/投票 `AB`，判断 `A`，主观题 `不会`；判断题会按实际“正确/错误”或“对/错”选项映射答案键。
- 题型编号：1 单选、2 多选、3 投票、4 填空、5 主观、6 判断；`isJudgment` 也会把任意两选项题目视为判断题。
- AI 答案必须严格匹配选项、数量和题型；空答案、歧义、未知选项和格式错误会被拒绝。`RainApi.submit()` 还会再次检查答案结构。
- 服务端已有答案会标记为已提交，避免重复提交；手动提交同样检查题目是否开放、房间是否有效、答案是否存在以及是否已提交。
- 题目开放要求 `dt > 0`，并使用事件中的服务器时间偏移计算本地发布时间和截止时间。
- 自动延迟按每题独立采样的 `N(μ, σ²)` 计算，默认 μ=65 秒、σ=10 秒，负值截断为 0；提交时间最迟压到截止前 5 秒。
- 发布时间 `dt` 改变会递增题目版本、取消旧定时器并丢弃未提交的旧答案，迟到 AI 结果不能覆盖新版本。
- 保存设置会立即重估开放题目：关闭自动答题/提交会取消待提交任务，开启后可为已开放题目准备答案；无关设置保存不应重置已启动的倒计时。
- 设置钳制范围：均值 0–600 秒、标准差 0–120 秒、AI 重试 0–10 次、AI 间隔 0–120 秒。
- 注意：`Engine._generate()` 自己执行首次请求和最多 `aiMaxRetries` 次重试，重试间至少等待 2 秒。`AiRequestScheduler.shared` 的全局 FIFO、限流和取消逻辑当前并不管理这些引擎请求。

### 签到与课件

- 上课期间优先使用显式位置签到状态；课后或直播状态查询失败时使用课堂报告。进行中的证据不足应保持 `unknown`，不能误判为未签到。
- 位置签到使用服务端提供的中心坐标，验证经纬度、查询当前状态、比较签到轮次指纹、去重并发请求，并在提交后验证最终状态。
- 已有完整课件且课堂结束超过两天会跳过；近期或不完整课件会重试。缺图会标记课件不完整，等待后续同步补齐。
- 并发 `sync()` 共享同一个 Future；单个课堂失败不应中断其他课堂同步。

## 本地数据布局

```text
<data>/accounts.json
<data>/users/<accountId>/state.json
<data>/users/<accountId>/ppt/<server>_<userId>/
  index.json
  decks/<deckId>.json
  decks/<deckId>/<slideNumber>.<jpg|png|webp>
```

- `accounts.json` 保存预创建账号、密码哈希和 `SHA-256(token) → accountId + expiry` 会话；账号 ID 仅允许 1–64 位字母、数字、`_`、`-` 且首字符须为字母或数字。
- 每个 `users/<accountId>/state.json` 保存该面板账号的设置、雨课堂 Cookie 和 AI API key。
- 课件索引保存题干、选项、正确答案、本人答案、正误、百分比分数和发布/提交时间；会过期的 CDN 图片 URL 不写入课件 JSON。
- 课件 ID 仅允许 1–40 位字母、数字、`_`、`-`；图片名仅允许 1–4 位数字及 `jpg`、`jpeg`、`png`、`webp` 扩展，以阻止路径穿越。
- 封面仅允许 HTTPS 下载，图片类型根据 PNG/JPEG/WebP 魔数识别，不信任扩展名。
- JSON 通过临时文件和 rename 更新；`accounts.json` 和各用户 `state.json` 分别经过实例写队列串行化。不要绕开 `Accounts`/`Store`/`Library` 直接并发写这些文件，也不要让两个实例共享同一文件。

## 构建、运行与测试

标准完整验证和构建：

```sh
sh build.sh build/ykt_server
```

脚本实际依次执行：

```sh
dart pub get
dart analyze bin lib test
dart test
dart compile exe bin/ykt_server.dart -o build/ykt_server
```

脚本支持自定义输出路径；未传参数时默认输出 `build/ykt_server`。国内环境可使用文档中的镜像：

```sh
PUB_HOSTED_URL=https://pub.flutter-io.cn sh build.sh build/ykt_server
```

本地首次设置密码和运行：

```sh
dart run bin/ykt_server.dart --data <数据目录> --user alice --set-password
dart run bin/ykt_server.dart --data <数据目录> --port 8730
```

也可运行编译后的二进制。密码至少 10 个字符，从 stdin 读取一行；设置密码后退出。重复执行可预创建其他账号或改密，改密只撤销该账号会话，变更后需重启。程序没有预创建账号时不会启动面板。旧单账号数据不会自动归属，迁移步骤见 `docs/server.md`。

修改代码后至少运行 `dart analyze bin lib test` 和 `dart test`；完整交付前运行 `sh build.sh`。可针对单个测试文件运行，例如：

```sh
dart test test/accounts_test.dart
dart test test/engine_test.dart
dart test test/library_test.dart
dart test test/web_test.dart
```

## 代码约定

- 使用 Dart 3.8 语法，包括 pattern switch、record、extension；普遍使用 `final`/`const`、两空格缩进和尾随逗号。
- 项目没有额外 lint 规则或格式化 CI；静态检查使用 SDK 默认分析配置。遵循邻近代码风格，避免为修改而引入新的架构层。
- `lib` 内使用相对 import，测试使用 `package:ykt_server/...` import。
- 外部 JSON 在领域边界通过 `Json` 别名和 `object`、`array`、`str`、`integer` 等辅助方法宽松规范化；不要假设雨课堂响应始终具有理想类型。
- UI、日志和面向用户的错误主要为中文，技术注释主要为英文；新增文本应遵循所在模块语言。
- 异步代码显式标注 `Future<void>`，使用 `unawaited` 和受保护的异步回调。引擎和测试通过工厂、loader、随机数源、轮询开关等 seam 隔离真实网络与时间行为。
- 保留会话代次、连接 epoch、题目版本、房间事件队列及 `_refreshing`/`_entering` 等并发保护；它们用于防止旧请求和重复事件破坏状态。
- 内存日志最多保留 400 条，状态快照只暴露最新 150 条。

## 测试策略

当前共 103 个 `test()`：`accounts_test.dart` 9 个、`engine_test.dart` 60 个、`library_test.dart` 13 个、`web_test.dart` 21 个。

- 雨课堂由继承 `RainApi` 的 `FakeApi` 和模拟 WebSocket 替代，测试不应访问真实雨课堂账号。
- AI 测试使用真实本地回环 HTTP 服务；Web 测试在随机回环端口启动真实 `HttpServer`/`HttpClient`。
- 持久化测试使用临时目录和真实文件系统。
- 延迟逻辑使用固定种子随机数，并以 20,000/5,000 次样本检查分布和非负截断。
- 覆盖重点包括事件顺序和时机、重复提交防护、重试、严格答案解析、签到来源、设置即时生效、状态持久化、课件同步重试与故障隔离、路径穿越、账号存储、跨账号配置/课堂/课件隔离、CSRF、登录限流、会话续期/过期和安全响应头。
- 当前没有针对真实 `RainApi` HTTP 解析、真实 `LiveConnection` 网络重连或 `AiRequestScheduler` 队列行为的专门测试。改动这些区域时不要误以为现有 102 项测试覆盖了真实外部协议。

## HTTP 与鉴权边界

无需面板会话的入口仅为 `/`、`/index.html`、`/app.js`、`/app.css`、`/ppt`、`/ppt/`、`/ppt.js`、`POST /api/auth/login` 和 `GET /api/auth/status`。其余状态、账号、设置、AI 模型、课堂操作及课件接口均需面板会话。

所有非 GET API（包括登录）都要求 `X-Ykt: 1`。登录体为 `{username, password}`，`/api/auth/status` 返回 `authed` 和 `username`。会话绑定账号 ID，所有业务接口只操作当前会话账号的数据。主要接口：

- `GET /api/state`：账号、课堂、题目、直播课件、脱敏设置、错误和日志。
- `POST /api/server`、`/api/qr/start`、`/api/qr/cancel`、`/api/logout`、`/api/refresh`：账号操作。
- `PUT /api/settings`、`POST /api/ai/models`：设置和模型列表。
- `POST /api/rooms/<lessonId>/enter`、`/location`、`/questions/<problemId>/answer`、`/submit`：课堂操作。
- `GET /api/ppt`、`/api/ppt/decks/<deckId>`、`/ppt/img/<deckId>/<file>`，`POST /api/ppt/sync`：课件库。

`/api/state` 中 AI key 只保留末四位，app-only 设置不会暴露。错误约定：参数/JSON 或 `ApiFailure` 为 400，未认证为 401，缺少 CSRF 头为 403，路由/资源不存在为 404，登录锁定为 429，意外错误为 500。

## 部署与运维

生产部署文档针对 Linux x64，构建机需要 Dart SDK ≥3.8，运行编译产物不需要 Dart SDK。标准目录为源码 `/opt/ykt-server/src`、二进制 `/opt/ykt-server/ykt_server`、数据 `/var/lib/ykt-server`。

1. 执行 `build.sh` 后用 `install -m 755` 安装二进制。
2. 使用专用 `ykt` 用户、权限 700 的数据目录和 `umask 077`，通过 `--user <账号> --set-password` 预创建账号。
3. 使用 `docs/server.md` 的 systemd unit：固定用户、`UMask=0077`、自动重启、严格文件系统保护和 `MemoryMax=300M`。
4. nginx 代理到 `127.0.0.1:8730`，限制请求体 128 KiB，再由 certbot 配置 HTTPS。
5. 更新时重新构建、安装并 `systemctl restart ykt-server`；状态与日志使用 `systemctl status ykt-server`、`journalctl -u ykt-server -f`。

重启后按面板账号分别恢复雨课堂登录和面板会话，并重新进入正在进行的课堂。某账号雨课堂登录失效只停止该账号自动化并要求重新扫码，目前没有主动通知。

## 安全注意事项

- 各用户 `state.json` 中雨课堂 Cookie 和 AI API key 是明文；`accounts.json` 中密码只存随机盐 PBKDF2-HMAC-SHA256（50,000 轮）哈希，面板会话只存 token 的 SHA-256 及绑定账号。凭证机密性依赖专用用户、文件权限和主机安全。
- Dart 代码本身不强制文件权限；生产安全依赖部署时的目录权限、`umask 077` 和 systemd `UMask=0077`。在非文档环境运行时必须自行确认权限。
- 面板 Cookie 为 `HttpOnly; Secure; SameSite=Strict`；会话 30 天有效，不足 15 天时访问续期。登录具有固定延迟、单 IP 5 次失败锁 15 分钟和全局 30 次失败锁 15 分钟。
- 响应包含严格 CSP、`nosniff`、`DENY`、`no-referrer`，包括课件图片在内均使用 `no-store`，避免切换账号后读取上一账号的浏览器缓存。
- 请求 JSON 有 10 秒读取超时和标称 64 KiB 限制，但大小检查发生在解码为字符串之后，不是流式内存上限。
- 登录限流会采用 `CF-Connecting-IP` 和 `X-Real-IP`；全局上限也意味未认证请求可能触发全员暂时锁定。
- 已认证管理员可配置任意 HTTP/HTTPS AI base URL，题目/幻灯片还可能触发服务端图片下载；这是 SSRF 与内网访问信任边界。`YKT_AI_PROXY` 只作用于 AI 模型和答题客户端，不改变图片下载或雨课堂连接。AI 图片在内存中累计，40 MB 限制是在每次下载后检查。
- 雨课堂请求强制 HTTPS、预期 host 和 443 端口、禁止重定向，并校验课堂凭据与服务端/用户/课堂的一致性。Cookie 域和跨实体 ID 也有校验，修改协议代码时不要削弱这些检查。
- 每个面板账号仅供一个雨课堂账号使用。服务器出口 IP 变化可能触发雨课堂风控，手机与服务端同时在线可能互相挤下线。
