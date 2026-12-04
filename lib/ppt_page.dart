// Courseware library page at /ppt. Shares /app.css with the panel.

const pptHtml = r'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<meta name="theme-color" content="#21252b">
<title>课件库 · 雨课堂助手</title>
<link rel="stylesheet" href="/app.css">
</head>
<body>
<header class="appbar">
  <a class="logo small link-reset" href="/" title="返回面板">雨</a>
  <h1>课件库</h1>
  <span id="syncChip" class="chip"></span>
  <span class="spacer"></span>
  <span id="syncInfo" class="dim small-text"></span>
  <button id="sync" class="btn tonal small">立即同步</button>
  <a class="btn text" href="/">返回面板</a>
</header>
<div id="needLogin" class="login hidden">
  <div class="card login-card elevated">
    <h1>请先登录面板</h1>
    <p class="dim">课件库只对已登录面板的浏览器开放。</p>
    <a class="btn filled center-text" href="/">前往登录</a>
  </div>
</div>
<main id="lib" class="layout hidden">
  <aside class="side">
    <section class="card tree-card">
      <label class="field"><input id="search" placeholder=" " autocomplete="off"><span>搜索课程、课堂或课件</span></label>
      <div id="tree" class="tree"></div>
    </section>
  </aside>
  <div class="main">
    <section class="card" id="viewer">
      <p class="empty">从左侧选择一份课件</p>
    </section>
  </div>
</main>
<div id="snackbar" class="snackbar"></div>
<script src="/ppt.js"></script>
</body>
</html>
''';

const pptJs = r'''
'use strict';
const $ = (id) => document.getElementById(id);
let index = null, current = null, onlyQuestions = false, pollTimer = null;
let authUsername = null, authChecking = false, reloading = false;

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
  snackbar.t = setTimeout(() => { s.className = 'snackbar'; }, 3500);
}

async function api(method, path) {
  const res = await fetch(path, { method, credentials: 'same-origin', headers: { 'X-Ykt': '1' } });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401) { showLogin(); throw new Error('请先登录面板'); }
  if (!res.ok) throw new Error(data.error || ('请求失败 ' + res.status));
  return data;
}

function showLogin() {
  clearTimeout(pollTimer);
  pollTimer = null;
  $('lib').classList.add('hidden');
  $('needLogin').classList.remove('hidden');
}

async function checkAuth() {
  if (authChecking || reloading) return false;
  authChecking = true;
  try {
    const s = await api('GET', '/api/auth/status');
    if (!s.authed) { showLogin(); return false; }
    if (authUsername !== null && authUsername !== s.username) {
      reloading = true;
      location.reload();
      return false;
    }
    authUsername = s.username;
    return true;
  } finally {
    authChecking = false;
  }
}

function verifyAuth() {
  checkAuth().catch(() => showLogin());
}

const fmtDate = (ms) => ms ? new Date(ms).toLocaleDateString('zh-CN', { month: 'numeric', day: 'numeric', weekday: 'short' }) : '';
const fmtDateTime = (ms) => ms ? new Date(ms).toLocaleString('zh-CN', { hour12: false, month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit' }) : '—';

async function loadIndex() {
  index = await api('GET', '/api/ppt');
  if ($('lib').classList.contains('hidden')) return;
  renderStatus();
  renderTree();
  const running = index.status && index.status.running;
  clearTimeout(pollTimer);
  if (running) pollTimer = setTimeout(() => loadIndex().catch(() => {}), 3000);
}

function renderStatus() {
  const st = index.status || {};
  const chip = $('syncChip');
  chip.textContent = st.running ? '同步中' : (st.errors ? '部分失败' : '已同步');
  chip.className = 'chip ' + (st.running ? 'warn' : st.errors ? 'bad' : 'ok');
  $('syncInfo').textContent = st.running ? st.progress : (st.lastSync ? '上次同步 ' + fmtDateTime(Date.parse(st.lastSync)) : (st.progress || '尚未同步'));
  $('sync').disabled = !!st.running;
}

function renderTree() {
  const q = $('search').value.trim().toLowerCase();
  const tree = $('tree');
  const nodes = [];
  for (const course of index.courses) {
    const courseText = (course.name + ' ' + (course.classroom || '')).toLowerCase();
    const lessons = course.lessons.map(l => {
      const lessonHit = !q || courseText.includes(q) || l.title.toLowerCase().includes(q);
      const decks = l.decks.filter(d => lessonHit || d.title.toLowerCase().includes(q));
      return decks.length ? { ...l, decks } : null;
    }).filter(Boolean);
    if (!lessons.length) continue;
    const deckCount = lessons.reduce((n, l) => n + l.decks.length, 0);
    nodes.push(el('details', { class: 'course', open: true },
      el('summary', {}, el('span', { class: 'course-name' }, course.name), el('span', { class: 'chip plain' }, deckCount + ' 份')),
      lessons.map(l => el('div', { class: 'lesson' },
        el('div', { class: 'lesson-title' }, el('span', {}, l.title), el('span', { class: 'dim small-text' }, fmtDate(l.startedAt))),
        l.decks.map(d => el('a', {
          class: 'deck-link' + (current && current.id === d.id ? ' active' : ''),
          href: '#deck=' + encodeURIComponent(d.id),
        }, el('span', { class: 'deck-title' }, d.title),
          el('span', { class: 'dim small-text' }, d.slides + ' 页' + (d.questions ? ' · ' + d.questions + ' 题' : '') + (d.complete ? '' : ' · 图片不全'))))))));
  }
  if (!nodes.length) {
    const st = index.status || {};
    nodes.push(el('p', { class: 'empty' }, q ? '没有匹配的课件' : (st.running ? '正在同步，请稍候…' : '还没有缓存的课件，点击右上角“立即同步”')));
  }
  tree.replaceChildren(...nodes);
}

async function openDeck(id) {
  const viewer = $('viewer');
  viewer.replaceChildren(el('p', { class: 'empty' }, '加载中…'));
  try {
    current = await api('GET', '/api/ppt/decks/' + encodeURIComponent(id));
  } catch (e) {
    current = null;
    viewer.replaceChildren(el('p', { class: 'empty' }, e.message));
    return;
  }
  renderTree();
  renderDeck();
  window.scrollTo({ top: 0 });
}

function renderDeck() {
  const d = current, viewer = $('viewer');
  const questions = d.slides.filter(s => s.question);
  const answered = questions.filter(s => s.question.mine);
  const right = questions.filter(s => s.question.isCorrect === true);
  const head = el('div', { class: 'deck-head' },
    el('div', {},
      el('h1', {}, d.title),
      el('p', { class: 'dim small-text' }, [d.course, d.lessonTitle, fmtDate(d.startedAt)].filter(Boolean).join(' · '))),
    el('div', { class: 'deck-stats' },
      el('span', { class: 'chip plain' }, d.slides.length + ' 页'),
      questions.length ? el('span', { class: 'chip purple plain' }, questions.length + ' 题') : null,
      questions.length ? el('span', { class: 'chip ' + (right.length === questions.length ? 'ok' : 'warn') }, '答对 ' + right.length + ' / 作答 ' + answered.length) : null,
      el('label', { class: 'switch inline-switch' },
        el('span', { class: 'label' }, '只看题目'),
        el('input', { type: 'checkbox', checked: onlyQuestions, onchange: (e) => { onlyQuestions = e.target.checked; renderDeck(); } }))));
  const slides = d.slides.filter(s => !onlyQuestions || s.question);
  viewer.replaceChildren(head, el('div', { class: 'ppt-slides' }, slides.length ? slides.map(s => renderSlide(d, s)) : el('p', { class: 'empty' }, '这份课件没有题目')));
}

function renderSlide(d, s) {
  const img = s.image
    ? el('img', { src: '/ppt/img/' + encodeURIComponent(d.id) + '/' + encodeURIComponent(s.image), alt: '第 ' + s.index + ' 页', loading: 'lazy' })
    : el('div', { class: 'no-image' }, '图片未缓存，下次同步时重试');
  return el('article', { class: 'ppt-slide' + (s.question ? ' has-q' : ''), id: 'slide-' + s.index },
    el('figure', {}, img, el('figcaption', {}, '第 ' + s.index + ' 页')),
    s.question ? renderQuestion(s.question) : null);
}

function renderQuestion(q) {
  const correct = new Set(/^[A-Z]+$/.test(q.correct || '') ? q.correct.split('') : []);
  const mine = new Set(/^[A-Z]+$/.test(q.mine || '') ? q.mine.split('') : []);
  const verdict = q.isCorrect === true ? ['ok', '✓ 回答正确'] : q.isCorrect === false ? ['bad', '✗ 回答错误'] : q.mine ? ['', '已作答'] : ['warn', '未作答'];
  return el('div', { class: 'ppt-q' },
    el('div', { class: 'q-head' },
      el('span', { class: 'chip purple plain' }, q.type),
      el('span', { class: 'chip ' + verdict[0] }, verdict[1]),
      q.score !== null && q.score !== undefined ? el('span', { class: 'chip plain' }, '得分 ' + Math.round(q.score) + '%') : null,
      el('div', { class: 'q-times' },
        el('span', {}, '发布 ', el('b', {}, fmtDateTime(q.sendTime))),
        el('span', { class: q.submitTime ? 'answered' : '' }, '作答 ', el('b', {}, fmtDateTime(q.submitTime))))),
    q.body ? el('div', { class: 'q-body' }, q.body) : null,
    q.options.length ? el('div', { class: 'opts' }, q.options.map(o => el('div', {
      class: 'opt' + (correct.has(o.key) ? ' correct' : '') + (mine.has(o.key) && !correct.has(o.key) ? ' wrong' : '') + (mine.has(o.key) ? ' mine' : ''),
    }, el('b', {}, o.key), el('span', {}, o.value), mine.has(o.key) ? el('em', {}, '我的选择') : null))) : null,
    el('div', { class: 'answer-line' },
      el('span', {}, '正确答案：', el('b', { class: 'good' }, q.correct || '—')),
      el('span', {}, '我的答案：', el('b', { class: q.isCorrect === false ? 'badtext' : '' }, q.mine || '—'))));
}

function route() {
  const m = /deck=([^&]+)/.exec(location.hash);
  if (m) openDeck(decodeURIComponent(m[1]));
}

$('search').addEventListener('input', () => index && renderTree());
$('sync').addEventListener('click', async () => {
  try {
    index = await api('POST', '/api/ppt/sync');
    renderStatus(); renderTree();
    snackbar('已开始同步，完成后列表会自动更新');
    clearTimeout(pollTimer);
    pollTimer = setTimeout(() => loadIndex().catch(() => {}), 2000);
  } catch (e) { snackbar(e.message, true); }
});
window.addEventListener('hashchange', route);
window.addEventListener('focus', verifyAuth);
window.addEventListener('pageshow', verifyAuth);

(async () => {
  try {
    if (!await checkAuth()) return;
    $('lib').classList.remove('hidden');
    await loadIndex();
    route();
  } catch (e) { showLogin(); }
})();
''';
