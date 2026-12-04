import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:ykt_server/core/domain/models.dart';
import 'package:ykt_server/store.dart';
import 'package:ykt_server/web.dart';

import 'fakes.dart';

class Reply {
  final int status;
  final HttpHeaders headers;
  final String body;
  Reply(this.status, this.headers, this.body);
  Json get json => object(jsonDecode(body));
}

void main() {
  late Harness h;
  late HttpServer server;
  late HttpClient client;
  String? cookie;

  Future<Reply> call(
    String method,
    String path, {
    Object? body,
    bool csrf = true,
    bool auth = true,
    String? rawBody,
    Map<String, String> headers = const {},
  }) async {
    final req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    if (csrf) req.headers.set('X-Ykt', '1');
    if (auth && cookie != null) req.headers.set('Cookie', cookie!);
    headers.forEach(req.headers.set);
    if (rawBody != null) {
      req.write(rawBody);
    } else if (body != null) {
      req.write(jsonEncode(body));
    }
    final res = await req.close();
    return Reply(res.statusCode, res.headers, await utf8.decodeStream(res));
  }

  Future<void> login() async {
    final r = await call(
      'POST',
      '/api/auth/login',
      body: {'password': 'correct-horse-battery'},
    );
    expect(r.status, 200);
    final set = r.headers['set-cookie']!.single;
    cookie = set.split(';').first;
  }

  setUp(() async {
    h = await Harness.create();
    server = await WebServer(
      h.engine,
      h.store,
      0,
      loginDelay: Duration.zero,
    ).start();
    client = HttpClient();
    cookie = null;
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  test('密码校验不阻塞事件循环', () async {
    var ticks = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 10), (_) => ticks++);
    final r = await call('POST', '/api/auth/login', body: {'password': 'wrong'});
    timer.cancel();
    expect(r.status, 401);
    expect(ticks, greaterThan(3));
  });

  test('静态页面带安全响应头', () async {
    final page = await call('GET', '/', csrf: false);
    expect(page.status, 200);
    expect(page.body, contains('雨课堂助手'));
    expect(page.headers.value('content-security-policy'), contains("script-src 'self'"));
    expect(page.headers.value('x-frame-options'), 'DENY');
    expect(page.headers.value('cache-control'), 'no-store');
    expect((await call('GET', '/app.js', csrf: false)).status, 200);
    expect((await call('GET', '/app.css', csrf: false)).status, 200);
    expect((await call('GET', '/nope', csrf: false)).status, 404);
  });

  test('未登录面板时接口全部拒绝', () async {
    for (final (method, path) in [
      ('GET', '/api/state'),
      ('POST', '/api/logout'),
      ('PUT', '/api/settings'),
      ('POST', '/api/qr/start'),
      ('POST', '/api/rooms/L1/enter'),
    ]) {
      final r = await call(method, path, body: method == 'GET' ? null : {});
      expect(r.status, 401, reason: '$method $path');
    }
    expect(h.api.calls, isEmpty);
    final status = await call('GET', '/api/auth/status');
    expect(status.json['authed'], isFalse);
  });

  test('缺少 X-Ykt 头的写请求被拒绝（CSRF）', () async {
    await login();
    final r = await call('POST', '/api/logout', csrf: false);
    expect(r.status, 403);
    expect(h.engine.account, isNotNull);
  });

  test('伪造或过期的会话无效', () async {
    cookie = 'ykt_session=forged';
    expect((await call('GET', '/api/state')).status, 401);
  });

  test('登录成功设置安全 Cookie，之后可读取状态', () async {
    await login();
    final set = (await call(
      'POST',
      '/api/auth/login',
      body: {'password': 'correct-horse-battery'},
    )).headers['set-cookie']!.single;
    expect(set, contains('HttpOnly'));
    expect(set, contains('Secure'));
    expect(set, contains('SameSite=Strict'));
    final state = await call('GET', '/api/state');
    expect(state.status, 200);
    expect(state.json['account']['name'], '测试用户');
    expect((await call('GET', '/api/auth/status')).json['authed'], isTrue);
  });

  test('密码错误 5 次后锁定，正确密码也被拒绝', () async {
    for (var i = 0; i < 5; i++) {
      final r = await call('POST', '/api/auth/login', body: {'password': 'wrong'});
      expect(r.status, 401);
    }
    final locked = await call(
      'POST',
      '/api/auth/login',
      body: {'password': 'correct-horse-battery'},
    );
    expect(locked.status, 429);
  });

  test('伪造不同 IP 头也会触发全局限制', timeout: const Timeout(Duration(minutes: 2)), () async {
    for (var i = 0; i < 30; i++) {
      await call(
        'POST',
        '/api/auth/login',
        body: {'password': 'wrong'},
        headers: {'CF-Connecting-IP': '10.0.0.$i'},
      );
    }
    final r = await call(
      'POST',
      '/api/auth/login',
      body: {'password': 'correct-horse-battery'},
      headers: {'CF-Connecting-IP': '10.9.9.9'},
    );
    expect(r.status, 429);
  });

  test('服务重启后同一浏览器无需重新登录', () async {
    await login();
    await server.close(force: true);
    server = await WebServer(h.engine, h.store, 0, loginDelay: Duration.zero).start();
    final r = await call('GET', '/api/state');
    expect(r.status, 200);
    final raw = await h.store.file.readAsString();
    expect(raw, isNot(contains(cookie!.split('=').last)), reason: '只保存哈希');
  });

  test('会话过半时自动续期并下发新 Cookie', () async {
    await login();
    final token = cookie!.split('=').last;
    await h.store.setPanelSessions({
      Store.sessionHash(token):
          DateTime.now().add(const Duration(days: 3)).millisecondsSinceEpoch,
    });
    await server.close(force: true);
    server = await WebServer(h.engine, h.store, 0, loginDelay: Duration.zero).start();
    final r = await call('GET', '/api/state');
    expect(r.status, 200);
    expect(r.headers['set-cookie']?.single, contains('Max-Age=${const Duration(days: 30).inSeconds}'));
    final expiry = h.store.panelSessions[Store.sessionHash(token)]!;
    expect(
      DateTime.fromMillisecondsSinceEpoch(expiry).difference(DateTime.now()).inDays,
      greaterThanOrEqualTo(29),
    );
  });

  test('过期会话被拒绝并清除', () async {
    await login();
    final token = cookie!.split('=').last;
    await h.store.setPanelSessions({
      Store.sessionHash(token):
          DateTime.now().subtract(const Duration(minutes: 1)).millisecondsSinceEpoch,
    });
    await server.close(force: true);
    server = await WebServer(h.engine, h.store, 0, loginDelay: Duration.zero).start();
    expect((await call('GET', '/api/state')).status, 401);
    expect(h.store.panelSessions, isEmpty);
  });

  test('修改面板密码会使所有会话失效', () async {
    await login();
    await h.store.setPassword('another-long-password');
    await server.close(force: true);
    server = await WebServer(h.engine, h.store, 0, loginDelay: Duration.zero).start();
    expect((await call('GET', '/api/state')).status, 401);
  });

  test('退出面板后会话失效', () async {
    await login();
    expect((await call('POST', '/api/auth/logout')).status, 200);
    expect((await call('GET', '/api/state')).status, 401);
    expect(h.store.panelSessions, isEmpty);
  });

  test('保存设置并隐藏 api_key', () async {
    await login();
    final r = await call(
      'PUT',
      '/api/settings',
      body: {'autoEnter': true, 'apiKey': 'sk-live-wxyz', 'model': 'm'},
    );
    expect(r.status, 200);
    expect(r.json['settings']['autoEnter'], isTrue);
    expect(r.json['settings']['apiKey'], '••••wxyz');
    expect(r.body, isNot(contains('sk-live')));
    expect(h.engine.settings.apiKey, 'sk-live-wxyz');
  });

  test('业务错误返回 400 和中文提示', () async {
    await login();
    final r = await call('POST', '/api/server', body: {'server': 'hetang'});
    expect(r.status, 400);
    expect(r.json['error'], contains('请先退出'));
  });

  test('获取模型缺少 base_url 时返回明确提示', () async {
    await login();
    final r = await call('POST', '/api/ai/models', body: {'baseUrl': '', 'apiKey': 'k'});
    expect(r.status, 400);
    expect(r.json['error'], '请先填写 AI base_url');
  });

  test('非法 JSON 返回 400', () async {
    await login();
    final r = await call('PUT', '/api/settings', rawBody: '{not json');
    expect(r.status, 400);
  });

  test('课堂接口：进入、作答、提交', () async {
    await login();
    h.engine.settings.autoSubmit = false;
    await h.engine.refresh();
    expect((await call('POST', '/api/rooms/L1/enter')).status, 200);
    final room = h.engine.rooms['L1']!;
    await h.engine.process(room, unlock('p1'));
    await until(() => room.questions['p1']!.answer != null);
    final state = (await call('GET', '/api/state')).json;
    final q = state['rooms'][0]['questions'][0];
    expect(q['open'], isTrue);
    expect(q['answer'], 'A');
    expect(
      (await call('POST', '/api/rooms/L1/questions/p1/answer', body: {'answer': 'D'})).status,
      200,
    );
    expect((await call('POST', '/api/rooms/L1/questions/p1/submit')).status, 200);
    expect(h.api.submitted['p1'], ['D']);
    expect((await call('POST', '/api/rooms/L1/questions/p9/submit')).status, 400);
    expect((await call('POST', '/api/rooms/L1/questions/p1/bogus')).status, 404);
    expect((await call('POST', '/api/rooms/L1/location')).status, 200);
  });

  test('扫码流程与退出账号', () async {
    await login();
    await call('POST', '/api/logout');
    expect(h.engine.account, isNull);
    final started = await call('POST', '/api/qr/start');
    expect(started.status, 200);
    expect(started.json['qr']['svg'], startsWith('<svg'));
    final cancelled = await call('POST', '/api/qr/cancel');
    expect(cancelled.json['qr'], isNull);
    final switched = await call('POST', '/api/server', body: {'server': 'changjiang'});
    expect(switched.json['server'], 'changjiang');
  });
}
