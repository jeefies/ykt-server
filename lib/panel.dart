// Single-page panel: OneDark palette, Material-style components.
// Served with a strict CSP (no inline script or style attributes).

const panelHtml = r'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<meta name="theme-color" content="#21252b">
<title>雨课堂助手</title>
<link rel="stylesheet" href="/app.css">
</head>
<body>
<div id="login" class="login hidden">
  <form id="loginForm" class="card login-card elevated">
    <div class="brand"><span class="logo">雨</span><div><h1>雨课堂助手</h1><p class="dim">服务端面板</p></div></div>
    <label class="field"><input id="username" type="text" placeholder=" " autocomplete="username" required><span>面板账号</span></label>
    <label class="field"><input id="password" type="password" placeholder=" " autocomplete="current-password" required><span>面板密码</span></label>
    <button type="submit" class="btn filled">进入面板</button>
    <p id="loginError" class="error-text"></p>
  </form>
</div>
<div id="app" class="hidden">
  <header class="appbar">
    <span class="logo small">雨</span>
    <h1>雨课堂助手</h1>
    <span id="connection" class="chip"></span>
    <span id="panelAccount" class="chip plain"></span>
    <span class="spacer"></span>
    <span id="refreshInfo" class="dim small-text"></span>
    <a class="btn text" href="/ppt">课件库</a>
    <button id="refresh" class="btn text" title="立即刷新正在上课的课堂">刷新</button>
    <button id="panelLogout" class="btn text">退出面板</button>
  </header>
  <main class="layout">
    <aside class="side">
      <section class="card">
        <h2>账号</h2>
        <div id="account"></div>
      </section>
      <section class="card">
        <h2>正在上课</h2>
        <div id="lessons"></div>
      </section>
      <section class="card">
        <h2>日志</h2>
        <ul id="logs" class="logs"></ul>
      </section>
      <section class="card">
        <h2>课件直播<span id="deckInfo" class="chip info hidden"></span><span class="spacer"></span><button id="follow" class="btn text small" type="button">跟随老师</button></h2>
        <p id="deckTitle" class="dim small-text deck-title"></p>
        <div id="screen" class="screen"></div>
      </section>
    </aside>
    <div class="main">
      <section class="card">
        <h2>课堂</h2>
        <div id="rooms"></div>
      </section>
      <section class="card">
        <h2>自动化设置<span id="dirty" class="chip warn hidden">未保存</span></h2>
        <form id="settings"></form>
      </section>
    </div>
  </main>
</div>
<div id="snackbar" class="snackbar"></div>
<script src="/app.js"></script>
</body>
</html>
''';

const panelCss = r'''
:root{
  --bg:#21252b;--surface:#282c34;--surface2:#2c313a;--surface3:#333842;--line:#3e4451;
  --fg:#abb2bf;--fg-strong:#d7dae0;--dim:#7f848e;
  --red:#e06c75;--green:#98c379;--yellow:#e5c07b;--blue:#61afef;--purple:#c678dd;--cyan:#56b6c2;--orange:#d19a66;
  --radius:14px;--shadow:0 1px 2px rgba(0,0,0,.35),0 4px 14px rgba(0,0,0,.25);
}
*{box-sizing:border-box}
html,body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.6 "Segoe UI",Roboto,"PingFang SC","Microsoft YaHei",sans-serif;-webkit-font-smoothing:antialiased}
.hidden{display:none!important}
h1{font-size:18px;font-weight:500;margin:0;color:var(--fg-strong);letter-spacing:.2px}
h2{font-size:13px;font-weight:600;margin:0 0 14px;color:var(--dim);text-transform:uppercase;letter-spacing:1px;display:flex;align-items:center;gap:10px}
.dim{color:var(--dim);margin:0}
.small-text{font-size:12px}
.error-text{color:var(--red);margin:4px 0 0;min-height:1em}
.spacer{flex:1}

/* Layout */
.appbar{position:sticky;top:0;z-index:5;display:flex;align-items:center;gap:12px;padding:10px 20px;background:var(--surface);box-shadow:0 2px 6px rgba(0,0,0,.35)}
.layout{display:grid;grid-template-columns:340px 1fr;gap:18px;padding:18px;max-width:1400px;margin:0 auto}
.side,.main{display:flex;flex-direction:column;gap:18px;min-width:0}
@media (max-width:900px){.layout{grid-template-columns:1fr}.appbar #refreshInfo{display:none}}
.card{background:var(--surface);border-radius:var(--radius);padding:18px 20px;box-shadow:var(--shadow)}
.card.elevated{box-shadow:0 8px 30px rgba(0,0,0,.45)}

/* Brand */
.logo{display:inline-grid;place-items:center;width:44px;height:44px;border-radius:12px;background:linear-gradient(135deg,var(--blue),var(--purple));color:#1e2127;font-weight:700;font-size:20px}
.logo.small{width:30px;height:30px;border-radius:8px;font-size:15px}
.brand{display:flex;gap:14px;align-items:center;margin-bottom:8px}
.login{min-height:100vh;display:grid;place-items:center;padding:20px}
.login-card{width:min(360px,100%);display:flex;flex-direction:column;gap:16px;padding:28px}

/* Buttons */
.btn{font:inherit;font-weight:500;border:0;border-radius:20px;padding:8px 18px;cursor:pointer;transition:background .15s,box-shadow .15s,opacity .15s;letter-spacing:.3px}
.btn.filled{background:var(--blue);color:#1e2127}
.btn.filled:hover{box-shadow:0 2px 8px rgba(97,175,239,.35);background:#74b9f1}
.btn.tonal{background:rgba(97,175,239,.14);color:var(--blue)}
.btn.tonal:hover{background:rgba(97,175,239,.24)}
.btn.text{background:transparent;color:var(--blue);padding:8px 12px}
.btn.text:hover{background:rgba(97,175,239,.10)}
.btn.danger{background:rgba(224,108,117,.14);color:var(--red)}
.btn.danger:hover{background:rgba(224,108,117,.24)}
.btn.small{padding:4px 12px;font-size:12px}
.btn:disabled{opacity:.4;cursor:default}
.actions{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-top:12px}

/* Chips */
.chip{display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:500;padding:2px 10px;border-radius:999px;background:var(--surface3);color:var(--fg);text-transform:none;letter-spacing:0;white-space:nowrap}
.chip::before{content:"";width:6px;height:6px;border-radius:50%;background:currentColor;opacity:.8}
.chip.ok{background:rgba(152,195,121,.14);color:var(--green)}
.chip.warn{background:rgba(229,192,123,.14);color:var(--yellow)}
.chip.bad{background:rgba(224,108,117,.14);color:var(--red)}
.chip.info{background:rgba(97,175,239,.14);color:var(--blue)}
.chip.purple{background:rgba(198,120,221,.14);color:var(--purple)}
.chip.plain::before{display:none}

/* Text fields (outlined, floating label) */
.field{position:relative;display:block}
.field input,.field select,.field textarea{width:100%;font:inherit;color:var(--fg-strong);background:var(--surface2);border:1px solid var(--line);border-radius:10px;padding:18px 12px 6px;outline:none;transition:border-color .15s,box-shadow .15s}
.field textarea{min-height:76px;resize:vertical}
.field select{appearance:none;cursor:pointer;background-image:linear-gradient(45deg,transparent 50%,var(--dim) 50%),linear-gradient(135deg,var(--dim) 50%,transparent 50%);background-position:calc(100% - 18px) 55%,calc(100% - 13px) 55%;background-size:5px 5px;background-repeat:no-repeat}
.field input:focus,.field select:focus,.field textarea:focus{border-color:var(--blue);box-shadow:0 0 0 3px rgba(97,175,239,.18)}
.field>span{position:absolute;left:12px;top:13px;font-size:14px;color:var(--dim);pointer-events:none;transition:all .15s}
.field input:focus+span,.field input:not(:placeholder-shown)+span,.field textarea:focus+span,.field textarea:not(:placeholder-shown)+span,.field select+span{top:4px;font-size:11px;color:var(--blue)}
.field .hint{display:block;font-size:11px;color:var(--dim);margin:4px 2px 0}
.inline{display:flex;gap:8px;align-items:flex-start}
.inline .field{flex:1}
.inline .btn{margin-top:7px}

/* Switch */
.switch{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 4px;cursor:pointer;border-bottom:1px solid var(--line)}
.switch:last-child{border-bottom:0}
.switch .label{color:var(--fg-strong)}
.switch .desc{display:block;font-size:12px;color:var(--dim)}
.switch input{appearance:none;flex:none;width:40px;height:22px;border-radius:11px;background:var(--line);position:relative;cursor:pointer;transition:background .2s;margin:0}
.switch input::after{content:"";position:absolute;top:3px;left:3px;width:16px;height:16px;border-radius:50%;background:var(--dim);transition:transform .2s,background .2s}
.switch input:checked{background:rgba(97,175,239,.45)}
.switch input:checked::after{transform:translateX(18px);background:var(--blue)}

/* Settings */
.settings-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:18px}
.group{background:var(--surface2);border-radius:12px;padding:14px 16px;display:flex;flex-direction:column;gap:12px}
.group h3{margin:0;font-size:13px;font-weight:600;color:var(--purple)}
.group.wide{grid-column:1/-1}
.two{display:grid;grid-template-columns:1fr 1fr;gap:12px}
.save-bar{position:sticky;bottom:12px;display:flex;justify-content:flex-end;gap:12px;align-items:center;margin-top:16px}

/* Account & lessons */
.account{display:flex;gap:12px;align-items:center}
.avatar{width:42px;height:42px;border-radius:50%;display:grid;place-items:center;background:rgba(198,120,221,.18);color:var(--purple);font-weight:600;font-size:17px;flex:none}
.account strong{color:var(--fg-strong);font-weight:500;display:block}
.qr{width:220px;height:220px;margin:12px auto 8px;padding:10px;background:#fff;border-radius:12px}
.qr svg,.qr img{width:100%;height:100%;display:block}
.center-text{text-align:center}
.list-item{display:flex;align-items:center;gap:10px;padding:10px 0;border-bottom:1px solid var(--line)}
.list-item:last-child{border-bottom:0}
.list-item .title{flex:1;color:var(--fg-strong);min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.empty{color:var(--dim);text-align:center;padding:18px 0;margin:0}

/* Rooms */
.room{background:var(--surface2);border-radius:12px;padding:16px;margin-bottom:14px;border-left:3px solid var(--blue)}
.room.ended{border-left-color:var(--line);opacity:.65}
.room:last-child{margin-bottom:0}
.room-head{display:flex;flex-wrap:wrap;align-items:center;gap:8px}
.room-head .title{font-size:16px;color:var(--fg-strong);font-weight:500;margin-right:auto}
.room-meta{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin-top:8px;color:var(--dim);font-size:12px}
.q{background:var(--surface);border-radius:10px;padding:12px 14px;margin-top:12px}
.q-head{display:flex;flex-wrap:wrap;align-items:center;gap:8px}
.q-body{white-space:pre-wrap;color:var(--fg-strong);margin:8px 0 6px}
.opts{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:6px}
.opt{display:flex;gap:8px;padding:6px 10px;border-radius:8px;background:var(--surface2);font-size:13px}
.opt b{color:var(--orange);font-weight:600}
.opt.picked{background:rgba(152,195,121,.14);outline:1px solid rgba(152,195,121,.5)}
.opt.picked b{color:var(--green)}
.countdown{font-variant-numeric:tabular-nums;color:var(--yellow);font-size:12px}
.q-times{margin-left:auto;display:flex;flex-direction:column;align-items:flex-end;gap:0;font-size:11px;line-height:1.5;color:var(--dim);font-variant-numeric:tabular-nums}
.q-times b{font-weight:500;color:var(--fg)}
.q-times .answered b{color:var(--green)}
.progress{height:3px;border-radius:2px;background:var(--line);margin-top:10px;overflow:hidden}
.progress>i{display:block;height:100%;background:var(--yellow);transition:width 1s linear}
.answer-row{display:flex;gap:8px;align-items:flex-start;margin-top:10px}
.answer-row .field{flex:1}
.answer-row .btn{margin-top:7px}
.submitted{margin-top:8px;color:var(--green);font-size:13px}

/* Live slide screen */
.deck-title{margin:-6px 0 10px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.screen{position:relative;max-height:440px;overflow-y:auto;display:flex;flex-direction:column;gap:10px;padding:4px 6px 4px 2px;scroll-behavior:smooth}
.screen::-webkit-scrollbar{width:8px}
.screen::-webkit-scrollbar-thumb{background:var(--line);border-radius:4px}
.slide{flex:none;margin:0;border-radius:10px;overflow:hidden;background:var(--surface2);outline:2px solid transparent;transition:outline-color .2s,opacity .2s;opacity:.55}
.slide img{display:block;width:100%;aspect-ratio:16/9;object-fit:contain;background:#1b1e23}
.slide figcaption{display:flex;align-items:center;justify-content:space-between;gap:8px;padding:4px 10px;font-size:11px;color:var(--dim)}
.slide.live{opacity:1;outline-color:var(--blue);box-shadow:0 0 0 4px rgba(97,175,239,.15)}
.slide.live figcaption{color:var(--blue)}
.slide.live figcaption>span:first-child::before{content:"● 正在播放  ";color:var(--red)}
#follow.paused{color:var(--yellow)}

/* Logs */
.logs{list-style:none;margin:0;padding:0;max-height:360px;overflow:auto;font:12px/1.55 "JetBrains Mono","Cascadia Code",Consolas,monospace}
.logs li{padding:3px 0;display:flex;gap:8px;border-bottom:1px solid rgba(62,68,81,.5)}
.logs time{color:var(--dim);flex:none}
.logs li.bad span{color:var(--red)}
.logs::-webkit-scrollbar{width:8px}
.logs::-webkit-scrollbar-thumb{background:var(--line);border-radius:4px}

/* Links */
a.btn,.link-reset{text-decoration:none;display:inline-block}
a.btn.center-text{text-align:center}

/* Courseware library (/ppt) */
.tree-card{position:sticky;top:70px;max-height:calc(100vh - 90px);display:flex;flex-direction:column;gap:12px}
.tree{overflow-y:auto;margin:0 -6px;padding:0 6px}
.tree::-webkit-scrollbar{width:8px}
.tree::-webkit-scrollbar-thumb{background:var(--line);border-radius:4px}
details.course{margin-bottom:6px}
details.course>summary{list-style:none;cursor:pointer;display:flex;align-items:center;justify-content:space-between;gap:8px;padding:8px 6px;border-radius:8px;color:var(--purple);font-weight:600}
details.course>summary::-webkit-details-marker{display:none}
details.course>summary::before{content:"▸";color:var(--dim);transition:transform .15s}
details.course[open]>summary::before{transform:rotate(90deg)}
details.course>summary .course-name{flex:1}
details.course>summary:hover{background:var(--surface2)}
.lesson{margin:4px 0 10px 14px;padding-left:10px;border-left:1px solid var(--line)}
.lesson-title{display:flex;justify-content:space-between;gap:8px;color:var(--fg-strong);font-size:13px;padding:2px 0 4px}
.deck-link{display:flex;flex-direction:column;padding:6px 10px;border-radius:8px;color:var(--fg);text-decoration:none;transition:background .15s}
.deck-link:hover{background:var(--surface2)}
.deck-link.active{background:rgba(97,175,239,.14);color:var(--blue)}
.deck-link .deck-title{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.deck-head{display:flex;flex-wrap:wrap;justify-content:space-between;gap:12px;align-items:flex-start;padding-bottom:14px;border-bottom:1px solid var(--line);margin-bottom:16px}
.deck-head p{margin:4px 0 0}
.deck-stats{display:flex;flex-wrap:wrap;gap:8px;align-items:center}
.switch.inline-switch{border:0;padding:0 0 0 6px;gap:8px}
.ppt-slides{display:flex;flex-direction:column;gap:18px}
.ppt-slide{background:var(--surface2);border-radius:12px;overflow:hidden}
.ppt-slide.has-q{outline:1px solid rgba(198,120,221,.35)}
.ppt-slide figure{margin:0}
.ppt-slide img{display:block;width:100%;aspect-ratio:16/9;object-fit:contain;background:#1b1e23}
.ppt-slide figcaption{padding:6px 12px;font-size:12px;color:var(--dim)}
.no-image{aspect-ratio:16/9;display:grid;place-items:center;color:var(--dim);background:#1b1e23}
.ppt-q{padding:4px 14px 14px}
.opt.correct{background:rgba(152,195,121,.14);outline:1px solid rgba(152,195,121,.55)}
.opt.correct b{color:var(--green)}
.opt.wrong{background:rgba(224,108,117,.12);outline:1px solid rgba(224,108,117,.5)}
.opt.wrong b{color:var(--red)}
.opt em{margin-left:auto;font-style:normal;font-size:11px;color:var(--blue);white-space:nowrap}
.answer-line{display:flex;flex-wrap:wrap;gap:18px;margin-top:10px;font-size:13px;color:var(--dim)}
.answer-line b{color:var(--fg-strong)}
.answer-line b.good{color:var(--green)}
.answer-line b.badtext{color:var(--red)}

/* Snackbar */
.snackbar{position:fixed;left:50%;bottom:24px;transform:translate(-50%,120px);background:var(--fg-strong);color:#1e2127;padding:12px 18px;border-radius:10px;box-shadow:0 6px 20px rgba(0,0,0,.5);max-width:min(560px,90vw);transition:transform .25s;z-index:10}
.snackbar.show{transform:translate(-50%,0)}
.snackbar.bad{background:var(--red);color:#1e2127}
''';

const panelJs = r'''
'use strict';
const $ = (id) => document.getElementById(id);
let state = null, settingsDirty = false, timer = null;

function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') node.className = v;
    else if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
    else if (v !== undefined && v !== null && v !== false) node.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat()) {
    if (c === null || c === undefined || c === false) continue;
    node.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return node;
}

function snackbar(text, bad) {
  const s = $('snackbar');
  s.textContent = text;
  s.className = 'snackbar show' + (bad ? ' bad' : '');
  clearTimeout(snackbar.t);
  snackbar.t = setTimeout(() => { s.className = 'snackbar' + (bad ? ' bad' : ''); }, 3500);
}

async function api(method, path, body) {
  const res = await fetch(path, {
    method,
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json', 'X-Ykt': '1' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401 && path !== '/api/auth/login') { showLogin(); throw new Error('请先登录面板'); }
  if (!res.ok) throw new Error(data.error || ('请求失败 ' + res.status));
  return data;
}

async function act(method, path, body, okText, button) {
  if (button) button.disabled = true;
  try {
    const data = await api(method, path, body);
    if (data && data.account !== undefined) render(data);
    if (okText) snackbar(okText);
    return data;
  } catch (e) {
    snackbar(e.message, true);
  } finally {
    if (button) button.disabled = false;
  }
}

function showLogin() {
  clearInterval(timer);
  timer = null;
  state = null;
  settingsDirty = false;
  deckKey = null;
  setFollow(true);
  $('app').classList.add('hidden');
  $('login').classList.remove('hidden');
  $('panelAccount').textContent = '';
  $('connection').textContent = '';
  $('connection').className = 'chip';
  $('refreshInfo').textContent = '';
  $('dirty').classList.add('hidden');
  for (const id of ['account', 'lessons', 'rooms', 'logs', 'settings', 'screen']) $(id).replaceChildren();
  $('deckInfo').textContent = '';
  $('deckInfo').classList.add('hidden');
  $('deckTitle').textContent = '';
  $('loginError').textContent = '';
  $('password').value = '';
  $('password').focus();
}

async function showApp(auth) {
  $('panelAccount').textContent = '当前账号：' + auth.username;
  $('login').classList.add('hidden');
  $('app').classList.remove('hidden');
  await poll();
  if ($('app').classList.contains('hidden')) return;
  clearInterval(timer);
  timer = setInterval(poll, 2000);
}

async function poll() {
  try {
    const s = await api('GET', '/api/state');
    if (!$('app').classList.contains('hidden')) render(s);
  } catch (e) {}
}

const fmtClock = (ms) => ms ? new Date(ms).toLocaleTimeString('zh-CN', { hour12: false }) : '—';
const fmtTime = (iso) => iso ? new Date(iso).toLocaleTimeString('zh-CN', { hour12: false }) : '';

function chipFor(text) {
  if (/已作答|已签到|已完成|正常|已提交/.test(text)) return 'ok';
  if (/失败|错误|未签到|无法/.test(text)) return 'bad';
  if (/秒后|正在|等待|确认|作答中|重连|连接中/.test(text)) return 'warn';
  return '';
}

function render(s) {
  state = s;
  $('refreshInfo').textContent = s.lastRefresh ? '上次刷新 ' + fmtTime(s.lastRefresh) : '';
  const conn = $('connection');
  conn.textContent = s.account ? '已登录' : '未登录';
  conn.className = 'chip ' + (s.account ? 'ok' : 'bad');
  renderAccount(s);
  renderLessons(s);
  renderRooms(s);
  if (!settingsDirty) renderSettings(s.settings);
  renderLogs(s.logs);
  renderScreen(s);
}

// Live slide screen: rebuilt only when the deck changes so images never
// flicker; follows the teacher unless the user scrolls it manually.
let deckKey = null, follow = true;
function setFollow(on) {
  follow = on;
  const b = $('follow');
  b.textContent = on ? '跟随老师' : '已暂停跟随 · 点击恢复';
  b.classList.toggle('paused', !on);
}
function scrollToLive(smooth) {
  const screen = $('screen'), cur = screen.querySelector('.slide.live');
  if (!cur) return;
  screen.scrollTo({ top: cur.offsetTop - 6, behavior: smooth ? 'smooth' : 'auto' });
}
function renderScreen(s) {
  const room = s.rooms.find(r => r.deck && !r.ended);
  const screen = $('screen'), info = $('deckInfo');
  if (!room) {
    if (deckKey !== '') {
      deckKey = '';
      screen.replaceChildren(el('p', { class: 'empty' }, '上课后，这里会实时显示老师正在播放的课件页'));
      info.classList.add('hidden');
      $('deckTitle').textContent = '';
    }
    return;
  }
  const d = room.deck, key = room.lessonId + ':' + d.id + ':' + d.slides.length;
  let fresh = false;
  if (key !== deckKey) {
    deckKey = key; fresh = true;
    screen.dataset.current = '';
    screen.replaceChildren(...d.slides.map((sl, i) => el('figure', { class: 'slide' },
      sl.url ? el('img', { src: sl.url, alt: '第 ' + (i + 1) + ' 页', loading: 'lazy', referrerpolicy: 'no-referrer' }) : el('div', { class: 'empty' }, '无预览'),
      el('figcaption', {}, el('span', {}, '第 ' + (i + 1) + ' 页'), sl.question ? el('span', { class: 'chip purple plain' }, sl.question) : null))));
  }
  info.textContent = (d.current + 1) + ' / ' + d.slides.length;
  info.classList.remove('hidden');
  $('deckTitle').textContent = room.title + ' · ' + d.title;
  if (screen.dataset.current !== String(d.current)) {
    screen.querySelectorAll('.slide.live').forEach(n => n.classList.remove('live'));
    const cur = screen.children[d.current];
    if (cur) cur.classList.add('live');
    screen.dataset.current = String(d.current);
    if (follow) requestAnimationFrame(() => scrollToLive(!fresh));
  }
}
// Manual wheel/touch scrolling pauses following.
['wheel', 'touchmove'].forEach(t => $('screen').addEventListener(t, () => setFollow(false), { passive: true }));
$('follow').addEventListener('click', () => { setFollow(true); scrollToLive(true); });

function renderAccount(s) {
  const box = $('account');
  const nodes = [];
  if (s.account) {
    const name = s.account.name || s.account.id;
    const server = (s.servers.find(x => x.name === s.server) || {}).label;
    nodes.push(el('div', { class: 'account' },
      el('div', { class: 'avatar' }, name.slice(0, 1)),
      el('div', {}, el('strong', {}, name), el('span', { class: 'dim small-text' }, [s.account.school, server].filter(Boolean).join(' · ')))));
    nodes.push(el('div', { class: 'actions' },
      el('button', { class: 'btn danger small', onclick: (e) => confirm('确定退出雨课堂账号？') && act('POST', '/api/logout', undefined, '已退出账号', e.currentTarget) }, '退出账号')));
  } else {
    const select = el('select', { onchange: (e) => act('POST', '/api/server', { server: e.target.value }, '已切换服务端') },
      s.servers.map(x => el('option', { value: x.name, selected: x.name === s.server }, x.label)));
    nodes.push(el('label', { class: 'field' }, select, el('span', {}, '雨课堂服务端')));
    if (s.qr) {
      const qr = el('div', { class: 'qr' });
      if (s.qr.svg) qr.innerHTML = s.qr.svg; // produced server-side by our own QR encoder
      else if (s.qr.image) qr.append(el('img', { src: s.qr.image, alt: '登录二维码' }));
      else qr.classList.add('hidden');
      nodes.push(qr, el('p', { class: 'dim center-text' }, s.qr.status));
      nodes.push(el('div', { class: 'actions' },
        el('button', { class: 'btn tonal small', onclick: (e) => act('POST', '/api/qr/start', undefined, null, e.currentTarget) }, '刷新二维码'),
        el('button', { class: 'btn text small', onclick: () => act('POST', '/api/qr/cancel') }, '取消')));
    } else {
      nodes.push(el('div', { class: 'actions' }, el('button', { class: 'btn filled', onclick: (e) => act('POST', '/api/qr/start', undefined, null, e.currentTarget) }, '微信扫码登录')));
    }
  }
  if (s.error) nodes.push(el('p', { class: 'error-text' }, s.error));
  box.replaceChildren(...nodes);
}

function renderLessons(s) {
  const box = $('lessons');
  if (!s.account) return box.replaceChildren(el('p', { class: 'empty' }, '登录后显示'));
  if (!s.liveLessons.length) return box.replaceChildren(el('p', { class: 'empty' }, '当前没有正在上课的课堂'));
  box.replaceChildren(...s.liveLessons.map(l => el('div', { class: 'list-item' },
    el('span', { class: 'title', title: l.title }, l.title),
    l.entered ? el('span', { class: 'chip ok' }, '已进入')
      : el('button', { class: 'btn tonal small', onclick: (e) => act('POST', '/api/rooms/' + encodeURIComponent(l.id) + '/enter', undefined, '已进入课堂', e.currentTarget) }, '进入并签到'))));
}

function renderRooms(s) {
  const box = $('rooms');
  if (!s.rooms.length) return box.replaceChildren(el('p', { class: 'empty' }, '暂无课堂。开启“自动进入课堂”后，上课时会自动进入。'));
  // Do not replace an answer box while it is being edited.
  const active = document.activeElement;
  if (box.contains(active) && active.tagName === 'INPUT') return;
  box.replaceChildren(...s.rooms.map(r => {
    const base = '/api/rooms/' + encodeURIComponent(r.lessonId);
    const questions = [...r.questions].reverse();
    return el('div', { class: 'room' + (r.ended ? ' ended' : '') },
      el('div', { class: 'room-head' },
        el('span', { class: 'title' }, r.title),
        el('span', { class: 'chip ' + (r.attendance === '已签到' ? 'ok' : r.attendance.startsWith('未签到') ? 'bad' : ''), title: [r.attendanceSource, r.attendanceCheckedAt ? '查询于 ' + fmtTime(r.attendanceCheckedAt) : ''].filter(Boolean).join(' · ') }, r.attendance),
        el('span', { class: 'chip ' + chipFor(r.status) }, r.status)),
      el('div', { class: 'room-meta' },
        el('span', {}, '位置签到：' + (r.location || '暂无')),
        r.ended ? null : el('button', { class: 'btn text small', onclick: (e) => act('POST', base + '/location', undefined, null, e.currentTarget) }, '立即位置签到')),
      questions.length ? questions.map(q => renderQuestion(base, q)) : el('p', { class: 'empty' }, '本节课暂未发布题目'));
  }));
}

function renderQuestion(base, q) {
  const qbase = base + '/questions/' + encodeURIComponent(q.id);
  const picked = new Set(q.answer && /^[A-Z]+$/.test(q.answer) ? q.answer.split('') : []);
  const left = q.deadline ? Math.max(0, Math.round((q.deadline - Date.now()) / 1000)) : null;
  const nodes = [
    el('div', { class: 'q-head' },
      el('span', { class: 'chip purple plain' }, q.type),
      el('span', { class: 'chip ' + chipFor(q.status) }, q.status),
      q.open && left !== null ? el('span', { class: 'countdown' }, '剩余 ' + left + ' 秒') : null,
      el('div', { class: 'q-times' },
        el('span', {}, '发布 ', el('b', {}, fmtClock(q.publishedAt))),
        el('span', { class: q.answeredAt ? 'answered' : '' }, '作答 ', el('b', {}, fmtClock(q.answeredAt))))),
    el('div', { class: 'q-body' }, q.body),
  ];
  const options = Object.entries(q.options);
  if (options.length) nodes.push(el('div', { class: 'opts' }, options.map(([k, v]) => el('div', { class: 'opt' + (picked.has(k) ? ' picked' : '') }, el('b', {}, k), el('span', {}, v)))));
  if (q.submitted) {
    nodes.push(el('div', { class: 'submitted' }, '✓ 已提交：' + (q.answer || '')));
  } else if (q.open) {
    const input = el('input', { value: q.answer || '', placeholder: ' ' });
    nodes.push(el('div', { class: 'answer-row' },
      el('label', { class: 'field' }, input, el('span', {}, '答案（如 A、AB 或文字）')),
      el('button', { class: 'btn tonal small', onclick: (e) => act('POST', qbase + '/answer', { answer: input.value }, '答案已更新', e.currentTarget) }, '保存'),
      el('button', { class: 'btn filled small', onclick: (e) => act('POST', qbase + '/submit', undefined, '已提交', e.currentTarget) }, '立即提交')));
  }
  return el('div', { class: 'q' }, nodes);
}

function renderLogs(logs) {
  $('logs').replaceChildren(...logs.map(l => el('li', { class: l.ok ? '' : 'bad' }, el('time', {}, fmtTime(l.at)), el('span', {}, l.text))));
}

// key, kind, label, extra
const groups = [
  { title: '课堂', fields: [
    ['autoEnter', 'switch', '自动进入课堂并签到', '每 25 秒检查一次正在上课的课堂'],
    ['autoLocationCheckin', 'switch', '自动位置签到', '使用服务端返回的中心坐标'],
  ] },
  { title: '答题', fields: [
    ['autoAnswer', 'switch', '自动生成答案', '题目发布后立即准备答案'],
    ['autoSubmit', 'switch', '自动提交答案', '按下方的随机延迟提交，截止前 5 秒必定提交'],
    ['answerMode', 'select', '答题方式', [['fixed', '固定答案'], ['ai', 'AI 答题']]],
    ['_delay', 'pair', [['submitDelayMean', '延迟均值 μ（秒）'], ['submitDelaySigma', '标准差 σ（秒）']]],
  ] },
  { title: '固定答案', fields: [
    ['_fixed1', 'pair', [['fixedSingleAnswer', '单选'], ['fixedMultipleAnswer', '多选 / 投票']]],
    ['_fixed2', 'pair', [['fixedJudgmentAnswer', '判断（A 正确 / B 错误）'], ['fixedSubjectiveAnswer', '主观题']]],
  ] },
  { title: 'AI', wide: true, fields: [
    ['_ai1', 'pair', [['baseUrl', 'base_url（默认 Tongji-Relay）'], ['apiKey', 'api_key（留空则不修改）', 'password']]],
    ['model', 'model', '模型'],
    ['_ai2', 'pair', [['slideScope', '发送课件', 'select', [['none', '不发送'], ['current', '当前页'], ['currentAndNext', '当前页和下一页'], ['all', '全部']]], ['aiMaxRetries', '最大重试次数', 'number']]],
    ['customPrompt', 'textarea', '提示词（{question} 会替换为题目）'],
    ['slidePrompt', 'textarea', '附带课件时的补充提示'],
  ] },
];
const numeric = new Set(['submitDelayMean', 'submitDelaySigma', 'aiMaxRetries']);

function input(key, label, kind, options, cfg) {
  let control;
  if (kind === 'select') control = el('select', { name: key }, options.map(([v, t]) => el('option', { value: v, selected: cfg[key] === v }, t)));
  else if (kind === 'textarea') control = el('textarea', { name: key, placeholder: ' ' }, cfg[key] || '');
  else if (kind === 'password') control = el('input', { name: key, type: 'password', value: '', placeholder: ' ', autocomplete: 'off' });
  else control = el('input', { name: key, type: numeric.has(key) ? 'number' : 'text', step: 'any', min: numeric.has(key) ? '0' : null, value: cfg[key] ?? '', placeholder: ' ', autocomplete: 'off' });
  const field = el('label', { class: 'field' }, control, el('span', {}, label));
  if (kind === 'password' && cfg[key]) field.append(el('small', { class: 'hint' }, '已保存：' + cfg[key]));
  return field;
}

function renderSettings(cfg) {
  const grid = el('div', { class: 'settings-grid' });
  for (const g of groups) {
    const box = el('div', { class: 'group' + (g.wide ? ' wide' : '') }, el('h3', {}, g.title));
    for (const [key, kind, label, extra] of g.fields) {
      if (kind === 'switch') {
        box.append(el('label', { class: 'switch' },
          el('span', {}, el('span', { class: 'label' }, label), el('small', { class: 'desc' }, extra)),
          el('input', { type: 'checkbox', name: key, checked: !!cfg[key] })));
      } else if (kind === 'pair') {
        box.append(el('div', { class: 'two' }, label.map(([k, l, t, o]) => input(k, l, t, o, cfg))));
      } else if (kind === 'model') {
        box.append(el('div', { class: 'inline' }, el('label', { class: 'field' },
          el('input', { name: key, value: cfg[key] || '', list: 'models', placeholder: ' ', autocomplete: 'off' }), el('span', {}, label)),
          el('datalist', { id: 'models' }),
          el('button', { type: 'button', class: 'btn tonal small', onclick: loadModels }, '获取模型')));
      } else {
        box.append(input(key, label, kind, extra, cfg));
      }
    }
    grid.append(box);
  }
  $('settings').replaceChildren(grid, el('div', { class: 'save-bar' },
    el('button', { type: 'button', class: 'btn text', onclick: () => { settingsDirty = false; $('dirty').classList.add('hidden'); renderSettings(state.settings); } }, '撤销修改'),
    el('button', { type: 'submit', class: 'btn filled' }, '保存设置')));
}

async function loadModels(e) {
  const form = $('settings');
  const data = await act('POST', '/api/ai/models', {
    baseUrl: form.elements.baseUrl.value,
    apiKey: form.elements.apiKey.value,
  }, null, e.currentTarget);
  if (!data) return;
  $('models').replaceChildren(...data.models.map(m => el('option', { value: m })));
  const model = form.elements.model;
  if (!model.value && data.models.length) { model.value = data.models[0]; markDirty(); }
  snackbar('可用模型：' + data.models.join('、') + '。选择后点击“保存设置”');
}

function markDirty() { settingsDirty = true; $('dirty').classList.remove('hidden'); }

$('settings').addEventListener('input', markDirty);
$('settings').addEventListener('change', markDirty);
$('settings').addEventListener('submit', async (e) => {
  e.preventDefault();
  const form = e.target, patch = {};
  for (const control of form.elements) {
    const key = control.name;
    if (!key) continue;
    if (control.type === 'checkbox') patch[key] = control.checked;
    else if (control.type === 'password') { if (control.value) patch[key] = control.value; }
    else if (numeric.has(key)) patch[key] = Number(control.value || 0);
    else patch[key] = control.value;
  }
  const data = await act('PUT', '/api/settings', patch, '设置已保存', e.submitter);
  if (data) { settingsDirty = false; $('dirty').classList.add('hidden'); renderSettings(data.settings); }
});

$('loginForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  $('loginError').textContent = '';
  const button = e.submitter; if (button) button.disabled = true;
  try {
    await api('POST', '/api/auth/login', { username: $('username').value, password: $('password').value });
    $('password').value = '';
    location.reload();
  } catch (err) { $('loginError').textContent = err.message; }
  finally { if (button) button.disabled = false; }
});
$('panelLogout').addEventListener('click', async () => { await api('POST', '/api/auth/logout').catch(() => {}); location.reload(); });
$('refresh').addEventListener('click', (e) => act('POST', '/api/refresh', undefined, '已刷新', e.currentTarget));

api('GET', '/api/auth/status').then(s => s.authed ? showApp(s) : showLogin()).catch(showLogin);
''';
