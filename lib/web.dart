import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'accounts.dart';
import 'core/domain/models.dart';
import 'engine.dart';
import 'library.dart';
import 'panel.dart';
import 'ppt_page.dart';

class _Attempts {
  int failures = 0;
  DateTime? lockedUntil;
}

/// Loopback-only HTTP server; nginx terminates TLS in front of it.
class WebServer {
  final Map<String, Engine> engines;
  final Accounts accounts;
  final int port;

  /// Persisted sessions bind a token hash to exactly one panel account.
  late final Map<String, AccountSession> _sessions = Map.from(
    accounts.sessions,
  );
  final _attempts = <String, _Attempts>{};
  final _globalFailures = <DateTime>[];
  static const _cookie = 'ykt_session';
  static const _ttl = Duration(days: 30);
  static const _renewBelow = Duration(days: 15);

  /// Login delay; tests shorten it.
  final Duration loginDelay;

  WebServer(
    this.engines,
    this.accounts,
    this.port, {
    this.loginDelay = const Duration(milliseconds: 600),
  });

  Future<HttpServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    server.autoCompress = true;
    server.listen((request) {
      unawaited(_handle(request));
    });
    stdout.writeln('网页面板已监听 127.0.0.1:$port');
    return server;
  }

  String _ip(HttpRequest r) =>
      r.headers.value('cf-connecting-ip') ??
      r.headers.value('x-real-ip') ??
      r.connectionInfo?.remoteAddress.address ??
      'unknown';

  String? _token(HttpRequest r) =>
      r.cookies.where((c) => c.name == _cookie).map((c) => c.value).firstOrNull;

  Future<void> _persistSessions() {
    final now = DateTime.now();
    _sessions.removeWhere((_, session) => session.expires.isBefore(now));
    return accounts.setSessions(_sessions);
  }

  void _setCookie(HttpRequest r, String token) => r.response.headers.add(
    'Set-Cookie',
    '$_cookie=$token; Path=/; Max-Age=${_ttl.inSeconds}; HttpOnly; Secure; SameSite=Strict',
  );

  /// Validates the session and slides its expiry forward when it is past the
  /// halfway point, so a browser used at least monthly stays signed in.
  Future<AccountSession?> _authed(HttpRequest r) async {
    final token = _token(r);
    if (token == null || token.length < 20) return null;
    final key = Accounts.sessionHash(token);
    final session = _sessions[key];
    final now = DateTime.now();
    if (session == null || !engines.containsKey(session.account)) return null;
    if (session.expires.isBefore(now)) {
      _sessions.remove(key);
      await _persistSessions();
      return null;
    }
    if (session.expires.difference(now) < _renewBelow) {
      final renewed = (account: session.account, expires: now.add(_ttl));
      _sessions[key] = renewed;
      await _persistSessions();
      _setCookie(r, token);
      return renewed;
    }
    return session;
  }

  void _headers(HttpResponse res) {
    final h = res.headers;
    h.set('X-Content-Type-Options', 'nosniff');
    h.set('X-Frame-Options', 'DENY');
    h.set('Referrer-Policy', 'no-referrer');
    h.set('Cache-Control', 'no-store');
    h.set(
      'Content-Security-Policy',
      "default-src 'self'; img-src 'self' data: https:; style-src 'self'; "
          "script-src 'self'; connect-src 'self'; frame-ancestors 'none'; "
          "base-uri 'none'; form-action 'self'",
    );
  }

  Future<void> _send(
    HttpRequest r,
    int status,
    Object body, {
    String type = 'application/json; charset=utf-8',
  }) async {
    final res = r.response;
    res.statusCode = status;
    _headers(res);
    res.headers.set('Content-Type', type);
    res.write(body is String ? body : jsonEncode(body));
    await res.close();
  }

  Future<Json> _body(HttpRequest r) async {
    final text = await utf8
        .decodeStream(r)
        .timeout(const Duration(seconds: 10));
    if (text.length > 64 * 1024) throw const ApiFailure('请求体过大');
    return text.isEmpty ? {} : object(jsonDecode(text));
  }

  Future<void> _handle(HttpRequest r) async {
    try {
      final path = r.uri.path;
      final method = r.method;
      if (method == 'GET' && (path == '/' || path == '/index.html')) {
        return await _send(r, 200, panelHtml, type: 'text/html; charset=utf-8');
      }
      if (method == 'GET' && path == '/app.js') {
        return await _send(
          r,
          200,
          panelJs,
          type: 'text/javascript; charset=utf-8',
        );
      }
      if (method == 'GET' && path == '/app.css') {
        return await _send(r, 200, panelCss, type: 'text/css; charset=utf-8');
      }
      if (method == 'GET' && (path == '/ppt' || path == '/ppt/')) {
        return await _send(r, 200, pptHtml, type: 'text/html; charset=utf-8');
      }
      if (method == 'GET' && path == '/ppt.js') {
        return await _send(
          r,
          200,
          pptJs,
          type: 'text/javascript; charset=utf-8',
        );
      }
      if (method == 'GET' && path.startsWith('/ppt/img/')) {
        final auth = await _authed(r);
        if (auth == null) {
          return await _send(r, 401, {'error': '请先登录面板'});
        }
        return await _image(
          r,
          engines[auth.account]!,
          path.substring('/ppt/img/'.length).split('/'),
        );
      }
      if (!path.startsWith('/api/'))
        return await _send(r, 404, {'error': '未找到'});
      // CSRF: SameSite=Strict cookie plus a custom header browsers will not
      // attach to cross-site form posts.
      if (method != 'GET' && r.headers.value('x-ykt') != '1') {
        return await _send(r, 403, {'error': '请求来源无效'});
      }
      if (path == '/api/auth/login' && method == 'POST') return await _login(r);
      if (path == '/api/auth/status' && method == 'GET') {
        final auth = await _authed(r);
        return await _send(r, 200, {
          'authed': auth != null,
          'username': auth?.account,
        });
      }
      final auth = await _authed(r);
      if (auth == null) {
        return await _send(r, 401, {'error': '请先登录面板'});
      }
      await _api(r, engines[auth.account]!, path, method);
    } on ApiFailure catch (e) {
      await _send(r, 400, {'error': e.message});
    } on FormatException {
      await _send(r, 400, {'error': '请求格式无效'});
    } catch (e) {
      stderr.writeln('面板请求出错：$e');
      try {
        await _send(r, 500, {'error': '服务器内部错误'});
      } catch (_) {}
    }
  }

  Future<void> _login(HttpRequest r) async {
    final ip = _ip(r);
    final attempts = _attempts.putIfAbsent(ip, _Attempts.new);
    final locked = attempts.lockedUntil;
    final now = DateTime.now();
    // Global cap: per-IP keys rely on forwarded headers that a client reaching
    // the origin directly could forge.
    _globalFailures.removeWhere(
      (t) => now.difference(t) > const Duration(minutes: 15),
    );
    if (_globalFailures.length >= 30 || locked != null && locked.isAfter(now)) {
      return await _send(r, 429, {'error': '尝试次数过多，请稍后再试'});
    }
    final body = await _body(r);
    final username = str(body['username']);
    // Constant delay blunts timing and brute force regardless of outcome.
    await Future<void>.delayed(loginDelay);
    if (!await accounts.verifyPassword(username, str(body['password']))) {
      attempts.failures++;
      _globalFailures.add(DateTime.now());
      if (attempts.failures >= 5) {
        attempts.lockedUntil = DateTime.now().add(const Duration(minutes: 15));
        attempts.failures = 0;
        stderr.writeln('面板登录多次失败，已锁定 15 分钟：$ip');
      }
      return await _send(r, 401, {'error': '用户名或密码错误'});
    }
    _attempts.remove(ip);
    final token = Accounts.token();
    _sessions[Accounts.sessionHash(token)] = (
      account: username,
      expires: DateTime.now().add(_ttl),
    );
    await _persistSessions();
    _setCookie(r, token);
    stdout.writeln('面板登录成功：$username（$ip）');
    return await _send(r, 200, {'ok': true, 'username': username});
  }

  Future<void> _image(HttpRequest r, Engine engine, List<String> parts) async {
    final file = parts.length == 2
        ? engine.library?.image(parts[0], parts[1])
        : null;
    if (file == null || !await file.exists()) {
      return await _send(r, 404, {'error': '图片不存在'});
    }
    final res = r.response;
    _headers(res);
    // Account switches must never reuse another account's cached image.
    res.headers.set('Content-Type', Library.contentType(parts[1]));
    await res.addStream(file.openRead());
    await res.close();
  }

  Future<void> _api(
    HttpRequest r,
    Engine engine,
    String path,
    String method,
  ) async {
    final parts = path.split('/').where((p) => p.isNotEmpty).toList();
    // parts[0] == 'api'
    switch ((method, parts.skip(1).join('/'))) {
      case ('POST', 'auth/logout'):
        final token = _token(r);
        if (token != null) {
          _sessions.remove(Accounts.sessionHash(token));
          await _persistSessions();
        }
        r.response.headers.add(
          'Set-Cookie',
          '$_cookie=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Strict',
        );
        return await _send(r, 200, {'ok': true});
      case ('GET', 'state'):
        return await _send(r, 200, engine.encode());
      case ('POST', 'server'):
        await engine.selectServer(str((await _body(r))['server']));
      case ('POST', 'qr/start'):
        await engine.startQr();
      case ('POST', 'qr/cancel'):
        engine.cancelQr();
      case ('POST', 'logout'):
        await engine.logout();
      case ('POST', 'refresh'):
        await engine.refresh();
      case ('PUT', 'settings'):
        await engine.updateSettings(await _body(r));
      case ('GET', 'ppt'):
        final lib = engine.library;
        if (lib == null)
          return await _send(r, 200, {
            'courses': [],
            'status': {'progress': '请先在面板中登录雨课堂'},
          });
        return await _send(r, 200, lib.indexView());
      case ('POST', 'ppt/sync'):
        final lib = engine.library;
        if (lib == null) throw const ApiFailure('请先在面板中登录雨课堂');
        unawaited(engine.syncLibrary().catchError((Object _) {}));
        // Let the sync flip its running flag before answering.
        await Future<void>.delayed(Duration.zero);
        return await _send(r, 200, lib.indexView());
      case ('POST', 'ai/models'):
        final body = await _body(r);
        return await _send(r, 200, {
          'models': await engine.aiModels(
            baseUrl: str(body['baseUrl']),
            apiKey: str(body['apiKey']),
          ),
        });
      default:
        if (method == 'GET' &&
            parts.length == 4 &&
            parts[1] == 'ppt' &&
            parts[2] == 'decks') {
          final deck = await engine.library?.deck(parts[3]);
          if (deck == null) return await _send(r, 404, {'error': '课件不存在'});
          return await _send(r, 200, deck);
        }
        // rooms/<lessonId>/enter | location | questions/<id>/submit | answer
        if (method == 'POST' && parts.length >= 4 && parts[1] == 'rooms') {
          final lessonId = parts[2];
          if (parts.length == 4 && parts[3] == 'enter') {
            await engine.enter(lessonId);
          } else if (parts.length == 4 && parts[3] == 'location') {
            final room = engine.rooms[lessonId];
            if (room == null) throw const ApiFailure('尚未进入该课堂');
            await engine.locationCheckin(room);
          } else if (parts.length == 6 && parts[3] == 'questions') {
            if (parts[5] == 'submit') {
              await engine.submitManually(lessonId, parts[4]);
            } else if (parts[5] == 'answer') {
              await engine.setAnswer(
                lessonId,
                parts[4],
                str((await _body(r))['answer']),
              );
            } else {
              return await _send(r, 404, {'error': '未找到'});
            }
          } else {
            return await _send(r, 404, {'error': '未找到'});
          }
        } else {
          return await _send(r, 404, {'error': '未找到'});
        }
    }
    return await _send(r, 200, engine.encode());
  }
}
