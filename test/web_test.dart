import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:ykt_server/accounts.dart';
import 'package:ykt_server/core/domain/models.dart';
import 'package:ykt_server/web.dart';

import 'fakes.dart';

const panelPassword = 'correct-horse-battery';

class Reply {
  final int status;
  final HttpHeaders headers;
  final String body;
  Reply(this.status, this.headers, this.body);
  Json get json => object(jsonDecode(body));
}

void main() {
  late Directory root;
  late Accounts accounts;
  late Harness alice, bob;
  late HttpServer server;
  late HttpClient client;
  final cookies = <String, String>{};

  Future<Reply> call(
    String method,
    String path, {
    Object? body,
    bool csrf = true,
    bool auth = true,
    String user = 'alice',
    String? rawBody,
    Map<String, String> headers = const {},
  }) async {
    final req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    if (csrf) req.headers.set('X-Ykt', '1');
    final cookie = cookies[user];
    if (auth && cookie != null) req.headers.set('Cookie', cookie);
    headers.forEach(req.headers.set);
    if (rawBody != null) {
      req.write(rawBody);
    } else if (body != null) {
      req.write(jsonEncode(body));
    }
    final res = await req.close();
    return Reply(res.statusCode, res.headers, await utf8.decodeStream(res));
  }

  Future<void> login([String user = 'alice']) async {
    final r = await call(
      'POST',
      '/api/auth/login',
      user: user,
      auth: false,
      body: {'username': user, 'password': panelPassword},
    );
    expect(r.status, 200);
    final set = r.headers['set-cookie']!.single;
    cookies[user] = set.split(';').first;
  }

  String token([String user = 'alice']) => cookies[user]!.split('=').last;

  Future<void> startServer() async {
    server = await WebServer(
      {'alice': alice.engine, 'bob': bob.engine},
      accounts,
      0,
      loginDelay: Duration.zero,
    ).start();
  }

  Future<void> restart() async {
    await server.close(force: true);
    await startServer();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ykt_web_test_');
    accounts = Accounts(root.path);
    await accounts.load();
    await accounts.setPassword('alice', panelPassword);
    await accounts.setPassword('bob', panelPassword);
    alice = await Harness.create(directory: '${root.path}/users/alice');
    bob = await Harness.create(directory: '${root.path}/users/bob');
    await startServer();
    client = HttpClient();
    cookies.clear();
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
    await alice.engine.dispose();
    await bob.engine.dispose();
    await root.delete(recursive: true);
  });

  test('密码校验不阻塞事件循环', () async {
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => ticks++,
    );
    final r = await call(
      'POST',
      '/api/auth/login',
      body: {'username': 'alice', 'password': 'wrong'},
    );
    timer.cancel();
    expect(r.status, 401);
    expect(r.json['error'], '用户名或密码错误');
    expect(ticks, greaterThan(3));
  });

  test('静态页面带安全响应头', () async {
    final page = await call('GET', '/', csrf: false);
    expect(page.status, 200);
    expect(page.body, contains('雨课堂助手'));
    expect(
      page.headers.value('content-security-policy'),
      contains("script-src 'self'"),
    );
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
    expect(alice.api.calls, isEmpty);
    expect(bob.api.calls, isEmpty);
    final status = await call('GET', '/api/auth/status');
    expect(status.json['authed'], isFalse);
    expect(status.json['username'], isNull);
  });

  test('缺少 X-Ykt 头的写请求被拒绝（CSRF）', () async {
    await login();
    final r = await call('POST', '/api/logout', csrf: false);
    expect(r.status, 403);
    expect(alice.engine.account, isNotNull);
  });

  test('伪造或过期的会话无效', () async {
    cookies['alice'] = 'ykt_session=forged';
    expect((await call('GET', '/api/state')).status, 401);
  });

  test('登录成功设置安全 Cookie，之后可读取状态', () async {
    await login();
    final set = (await call(
      'POST',
      '/api/auth/login',
      body: {'username': 'alice', 'password': panelPassword},
    )).headers['set-cookie']!.single;
    expect(set, contains('HttpOnly'));
    expect(set, contains('Secure'));
    expect(set, contains('SameSite=Strict'));
    final state = await call('GET', '/api/state');
    expect(state.status, 200);
    expect(state.json['account']['name'], '测试用户');
    final status = await call('GET', '/api/auth/status');
    expect(status.json['authed'], isTrue);
    expect(status.json['username'], 'alice');
  });

  test('密码错误 5 次后锁定，正确密码也被拒绝', () async {
    for (var i = 0; i < 5; i++) {
      final r = await call(
        'POST',
        '/api/auth/login',
        body: {'username': 'alice', 'password': 'wrong'},
      );
      expect(r.status, 401);
      expect(r.json['error'], '用户名或密码错误');
    }
    final locked = await call(
      'POST',
      '/api/auth/login',
      body: {'username': 'alice', 'password': panelPassword},
    );
    expect(locked.status, 429);
  });

  test(
    '伪造不同 IP 头也会触发全局限制',
    timeout: const Timeout(Duration(minutes: 2)),
    () async {
      for (var i = 0; i < 30; i++) {
        await call(
          'POST',
          '/api/auth/login',
          body: {'username': 'alice', 'password': 'wrong'},
          headers: {'CF-Connecting-IP': '10.0.0.$i'},
        );
      }
      final r = await call(
        'POST',
        '/api/auth/login',
        body: {'username': 'alice', 'password': panelPassword},
        headers: {'CF-Connecting-IP': '10.9.9.9'},
      );
      expect(r.status, 429);
    },
  );

  test('两个 token 重启后仍路由到各自账号', () async {
    await login();
    await login('bob');
    expect(
      (await call(
        'PUT',
        '/api/settings',
        body: {'model': 'alice-model'},
      )).status,
      200,
    );
    expect(
      (await call(
        'PUT',
        '/api/settings',
        user: 'bob',
        body: {'model': 'bob-model'},
      )).status,
      200,
    );

    await restart();

    for (final user in ['alice', 'bob']) {
      final status = await call('GET', '/api/auth/status', user: user);
      expect(status.json['authed'], isTrue);
      expect(status.json['username'], user);
      final state = await call('GET', '/api/state', user: user);
      expect(state.status, 200);
      expect(state.json['settings']['model'], '$user-model');
    }
    final raw = await accounts.file.readAsString();
    for (final user in ['alice', 'bob']) {
      expect(raw, isNot(contains(token(user))), reason: 'accounts.json 只保存哈希');
    }
  });

  test('会话过半时自动续期并下发新 Cookie，不影响另一账号', () async {
    await login();
    await login('bob');
    final aliceHash = Accounts.sessionHash(token());
    final bobHash = Accounts.sessionHash(token('bob'));
    final updated = Map<String, AccountSession>.from(accounts.sessions);
    updated[aliceHash] = (
      account: 'alice',
      expires: DateTime.now().add(const Duration(days: 3)),
    );
    await accounts.setSessions(updated);
    await restart();

    final r = await call('GET', '/api/state');
    expect(r.status, 200);
    expect(
      r.headers['set-cookie']?.single,
      contains('Max-Age=${const Duration(days: 30).inSeconds}'),
    );
    final expiry = accounts.sessions[aliceHash]!;
    expect(expiry.account, 'alice');
    expect(
      expiry.expires.difference(DateTime.now()).inDays,
      greaterThanOrEqualTo(29),
    );
    expect(accounts.sessions[bobHash]?.account, 'bob');
    expect((await call('GET', '/api/state', user: 'bob')).status, 200);
  });

  test('过期会话被拒绝并清除，不影响另一账号', () async {
    await login();
    await login('bob');
    final aliceHash = Accounts.sessionHash(token());
    final bobHash = Accounts.sessionHash(token('bob'));
    final updated = Map<String, AccountSession>.from(accounts.sessions);
    updated[aliceHash] = (
      account: 'alice',
      expires: DateTime.now().subtract(const Duration(minutes: 1)),
    );
    await accounts.setSessions(updated);
    await restart();

    expect((await call('GET', '/api/state')).status, 401);
    expect(accounts.sessions.keys, isNot(contains(aliceHash)));
    expect(accounts.sessions[bobHash]?.account, 'bob');
    expect((await call('GET', '/api/state', user: 'bob')).status, 200);
  });

  test('修改面板密码只撤销目标账号的会话', () async {
    await login();
    await login('bob');
    final aliceHash = Accounts.sessionHash(token());
    final bobHash = Accounts.sessionHash(token('bob'));
    await accounts.setPassword('alice', 'another-long-password');
    await restart();

    expect((await call('GET', '/api/state')).status, 401);
    expect(accounts.sessions.keys, isNot(contains(aliceHash)));
    expect(accounts.sessions[bobHash]?.account, 'bob');
    expect((await call('GET', '/api/state', user: 'bob')).status, 200);
  });

  test('退出面板只使目标账号会话失效', () async {
    await login();
    await login('bob');
    final aliceHash = Accounts.sessionHash(token());
    final bobHash = Accounts.sessionHash(token('bob'));

    expect((await call('POST', '/api/auth/logout')).status, 200);
    expect((await call('GET', '/api/state')).status, 401);
    expect((await call('GET', '/api/state', user: 'bob')).status, 200);
    expect(accounts.sessions.keys, isNot(contains(aliceHash)));
    expect(accounts.sessions[bobHash]?.account, 'bob');
  });

  test('保存设置并隐藏 api_key，且不影响另一账号', () async {
    await login();
    await login('bob');
    final r = await call(
      'PUT',
      '/api/settings',
      body: {'autoEnter': true, 'apiKey': 'sk-live-wxyz', 'model': 'm'},
    );
    expect(r.status, 200);
    expect(r.json['settings']['autoEnter'], isTrue);
    expect(r.json['settings']['apiKey'], '••••wxyz');
    expect(r.json['settings']['baseUrl'], defaultAiBaseUrl);
    expect(r.body, isNot(contains('sk-live')));
    expect(alice.engine.settings.apiKey, 'sk-live-wxyz');

    final other = await call('GET', '/api/state', user: 'bob');
    expect(other.status, 200);
    expect(other.json['settings']['autoEnter'], isFalse);
    expect(other.json['settings']['apiKey'], isEmpty);
    expect(other.json['settings']['model'], isNot('m'));
    expect(bob.engine.settings.apiKey, isEmpty);
  });

  test('业务错误返回 400 和中文提示', () async {
    await login();
    final r = await call('POST', '/api/server', body: {'server': 'hetang'});
    expect(r.status, 400);
    expect(r.json['error'], contains('请先退出'));
  });

  test('获取模型缺少 base_url 时返回明确提示', () async {
    await login();
    alice.engine.settings.baseUrl = '';
    final r = await call(
      'POST',
      '/api/ai/models',
      body: {'baseUrl': '', 'apiKey': 'k'},
    );
    expect(r.status, 400);
    expect(r.json['error'], '请先填写 AI base_url');
  });

  test('非法 JSON 返回 400', () async {
    await login();
    final r = await call('PUT', '/api/settings', rawBody: '{not json');
    expect(r.status, 400);
  });

  test('未预创建用户登录失败且与错误密码同文案', () async {
    final wrong = await call(
      'POST',
      '/api/auth/login',
      body: {'username': 'alice', 'password': 'wrong'},
    );
    final missing = await call(
      'POST',
      '/api/auth/login',
      body: {'username': 'charlie', 'password': panelPassword},
    );
    expect(wrong.status, 401);
    expect(missing.status, 401);
    expect(wrong.json['error'], '用户名或密码错误');
    expect(missing.json['error'], wrong.json['error']);
    expect(missing.headers['set-cookie'], isNull);
  });

  test('不存在注册 API', () async {
    await login();
    for (final path in ['/api/register', '/api/auth/register']) {
      final r = await call(
        'POST',
        path,
        body: {'username': 'charlie', 'password': panelPassword},
      );
      expect(r.status, 404, reason: path);
      expect(r.json['error'], '未找到');
    }
    expect(accounts.ids, unorderedEquals(['alice', 'bob']));
  });

  test('课堂接口：进入、作答、提交只修改目标账号', () async {
    await login();
    await login('bob');
    alice.engine.settings.autoSubmit = false;
    await alice.engine.refresh();
    expect((await call('POST', '/api/rooms/L1/enter')).status, 200);
    expect(bob.engine.liveLessons, isEmpty);
    expect(bob.engine.rooms, isEmpty);

    final room = alice.engine.rooms['L1']!;
    await alice.engine.process(room, unlock('p1'));
    await until(() => room.questions['p1']!.answer != null);
    final state = (await call('GET', '/api/state')).json;
    final q = state['rooms'][0]['questions'][0];
    expect(q['open'], isTrue);
    expect(q['answer'], 'A');
    expect(
      (await call(
        'POST',
        '/api/rooms/L1/questions/p1/answer',
        body: {'answer': 'D'},
      )).status,
      200,
    );
    expect(
      (await call('POST', '/api/rooms/L1/questions/p1/submit')).status,
      200,
    );
    expect(alice.api.submitted['p1'], ['D']);
    expect(
      (await call('POST', '/api/rooms/L1/questions/p9/submit')).status,
      400,
    );
    expect(
      (await call('POST', '/api/rooms/L1/questions/p1/bogus')).status,
      404,
    );
    expect((await call('POST', '/api/rooms/L1/location')).status, 200);

    final other = await call('GET', '/api/state', user: 'bob');
    expect(other.status, 200);
    expect(other.json['rooms'], isEmpty);
    expect(bob.engine.rooms, isEmpty);
    expect(bob.api.submitted, isEmpty);
  });

  test('扫码流程与退出雨课堂账号不影响另一账号', () async {
    await login();
    await login('bob');
    final bobServer = bob.engine.server;
    await call('POST', '/api/logout');
    expect(alice.engine.account, isNull);
    expect(bob.engine.account, isNotNull);
    expect((await call('GET', '/api/state', user: 'bob')).status, 200);

    final started = await call('POST', '/api/qr/start');
    expect(started.status, 200);
    expect(started.json['qr']['svg'], startsWith('<svg'));
    final cancelled = await call('POST', '/api/qr/cancel');
    expect(cancelled.json['qr'], isNull);
    final switched = await call(
      'POST',
      '/api/server',
      body: {'server': 'changjiang'},
    );
    expect(switched.json['server'], 'changjiang');
    expect(bob.engine.server, bobServer);
  });
}
