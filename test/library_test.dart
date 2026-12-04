import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:ykt_server/accounts.dart';
import 'package:ykt_server/core/domain/models.dart';
import 'package:ykt_server/engine.dart';
import 'package:ykt_server/library.dart';
import 'package:ykt_server/web.dart';

import 'fakes.dart';

final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4]);

Json summary(String id, {int slides = 3}) => {
  'presentation': {'id': id, 'title': '课件 $id'},
  'slides': [
    for (var i = 1; i <= slides; i++)
      {
        'index': i,
        'cover': 'https://cdn.example/$id/$i.jpg?auth_key=x',
        if (i == 2)
          'problem': {
            'problemId': 'q$id',
            'sendTime': 1795758221659,
            'content': {
              'problemType': 1,
              'body': '<p>K<sub>6</sub> 的边数是？</p>',
              'score': 100,
              'answer': ['B'],
              'options': [
                {'key': 'A', 'value': '6'},
                {'key': 'B', 'value': '15'},
                {'key': 'C', 'value': '30'},
                {'key': 'D', 'value': '5'},
              ],
            },
          },
        if (i == 2)
          'result': {
            'answer': ['A'],
            'correctAnswer': ['B'],
            'score': 0,
            'correct': false,
            'submitTime': 1795758251833,
          },
      },
  ],
};

class Setup {
  final Harness h;
  final Library lib;
  final summaries = <String>[];
  final downloads = <String>[];
  Set<String> failingImages = {};
  Setup(this.h, this.lib);
}

Future<Setup> setup() async {
  final h = await Harness.create();
  final dir = await Directory.systemTemp.createTemp('ykt_lib_');
  late Setup s;
  final lib = Library(
    dir.path,
    api: () => h.engine.api,
    log: h.engine.log,
    pause: Duration.zero,
    summaryLoader: (lessonId, id) async {
      s.summaries.add(id);
      return summary(id);
    },
    imageLoader: (url) async {
      s.downloads.add(url);
      if (s.failingImages.any(url.contains)) throw const ApiFailure('下载失败');
      return jpeg;
    },
  );
  await lib.load();
  s = Setup(h, lib);
  return s;
}

void main() {
  test('同步缓存课件、图片和题目（含正确答案与本人答案）', () async {
    final s = await setup();
    await s.lib.sync();
    expect(s.lib.running, isFalse);
    expect(s.lib.lastErrors, 0);
    final view = s.lib.indexView();
    final course = view['courses'].single;
    expect(course['name'], '组合数学');
    final lessons = course['lessons'] as List;
    expect(lessons.map((l) => l['title']), contains('第一次课'));
    // Newest lesson first.
    expect(
      integer(lessons.first['startedAt']),
      greaterThan(integer(lessons.last['startedAt'])),
    );
    final deck = (await s.lib.deck('100'))!;
    expect(deck['title'], '课件 100');
    expect(deck['course'], '组合数学');
    final slides = deck['slides'] as List;
    expect(slides, hasLength(3));
    expect(slides.first['image'], '1.jpg');
    expect(await s.lib.image('100', '1.jpg')!.readAsBytes(), jpeg);
    final q = slides[1]['question'];
    expect(q['body'], 'K6 的边数是？');
    expect(q['type'], '单选题');
    expect(q['correct'], 'B');
    expect(q['mine'], 'A');
    expect(q['isCorrect'], isFalse);
    expect(q['score'], 0);
    expect(q['options'], hasLength(4));
    expect(q['sendTime'], 1795758221659);
    expect(slides.first['question'], isNull);
    // The persisted file never keeps expiring CDN links.
    expect(
      await File('${s.lib.root.path}/decks/100.json').readAsString(),
      isNot(contains('auth_key')),
    );
  });

  test('旧课完整缓存后跳过，近两天的课重新同步，正在上的课不同步', () async {
    final s = await setup();
    await s.lib.sync(skip: {'L1'});
    expect(s.summaries, containsAll(['100', '200']));
    expect(s.summaries, isNot(contains('deck1')));
    s.summaries.clear();
    s.downloads.clear();
    s.h.api.calls.clear();
    await s.lib.sync(skip: {'L1'});
    expect(s.h.api.calls, isNot(contains('detail:H1')));
    expect(s.h.api.calls, contains('detail:H2'));
    expect(s.summaries, ['200']);
    expect(s.downloads, isEmpty, reason: '已有图片不重复下载');
  });

  test('图片下载失败时标记不完整，下次同步补齐', () async {
    final s = await setup();
    s.failingImages = {'/100/2.jpg'};
    await s.lib.sync();
    final deck = (await s.lib.deck('100'))!;
    expect(deck['slides'][1]['image'], '');
    expect(
      s.lib.indexView()['courses'][0]['lessons'].firstWhere(
        (l) => l['id'] == 'H1',
      )['decks'][0]['complete'],
      isFalse,
    );
    s.failingImages = {};
    s.downloads.clear();
    await s.lib.sync();
    expect(s.downloads, ['https://cdn.example/100/2.jpg?auth_key=x']);
    final again = (await s.lib.deck('100'))!;
    expect(again['slides'][1]['image'], '2.jpg');
  });

  test('单节课失败不影响其他课', () async {
    final s = await setup();
    final lib = Library(
      s.lib.root.path,
      api: () => s.h.engine.api,
      log: s.h.engine.log,
      pause: Duration.zero,
      summaryLoader: (lessonId, id) async =>
          id == '100' ? throw const ApiFailure('课件摘要不可用') : summary(id),
      imageLoader: (_) async => jpeg,
    );
    await lib.load();
    await lib.sync();
    expect(lib.lastErrors, 1);
    expect(await lib.deck('200'), isNotNull);
    expect(lib.progress, contains('1 节课失败'));
  });

  test('拒绝路径穿越', () async {
    final s = await setup();
    expect(s.lib.image('..', '1.jpg'), isNull);
    expect(s.lib.image('100', '../../state.json'), isNull);
    expect(s.lib.image('100', '1.jpg/../x'), isNull);
    expect(s.lib.image('100/..', '1.jpg'), isNull);
    expect(await s.lib.deck('../index'), isNull);
    expect(await s.lib.deck(''), isNull);
  });

  test('并发同步只执行一次', () async {
    final s = await setup();
    await Future.wait([s.lib.sync(), s.lib.sync(), s.lib.sync()]);
    expect(s.h.api.calls.where((c) => c == 'courses'), hasLength(1));
  });

  test('索引重启后仍可读取', () async {
    final s = await setup();
    await s.lib.sync();
    final reopened = Library(
      s.lib.root.path,
      api: () => s.h.engine.api,
      log: s.h.engine.log,
    );
    await reopened.load();
    expect(reopened.indexView()['courses'][0]['lessons'], hasLength(3));
    expect(reopened.lastSync, isNotNull);
  });

  test('课件库按账号隔离，退出后关闭', () async {
    final h = await Harness.create();
    await h.engine.openLibrary();
    expect(h.engine.library!.root.path, endsWith('/ppt/standard_u1'));
    await h.engine.logout();
    expect(h.engine.library, isNull);
    expect(() => h.engine.syncLibrary(), throwsA(isA<ApiFailure>()));
  });

  group('网页', () {
    late Setup s;
    late HttpServer server;
    late HttpClient client;
    late Accounts accounts;
    late Map<String, Engine> engines;
    String? cookie;

    Future<HttpClientResponse> get(String path, {bool auth = true}) async {
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}$path'),
      );
      if (auth && cookie != null) req.headers.set('Cookie', cookie!);
      return req.close();
    }

    setUp(() async {
      s = await setup();
      s.h.engine.library = s.lib;
      await s.lib.sync();
      accounts = Accounts(s.h.store.file.parent.path);
      await accounts.load();
      await accounts.setPassword('alice', 'correct-horse-battery');
      engines = {'alice': s.h.engine};
      server = await WebServer(
        engines,
        accounts,
        0,
        loginDelay: Duration.zero,
      ).start();
      client = HttpClient();
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.port}/api/auth/login'),
      );
      req.headers.set('X-Ykt', '1');
      req.write(
        jsonEncode({'username': 'alice', 'password': 'correct-horse-battery'}),
      );
      final res = await req.close();
      await res.drain<void>();
      cookie = res.headers['set-cookie']!.single.split(';').first;
    });

    tearDown(() async {
      client.close(force: true);
      await server.close(force: true);
      await s.h.engine.dispose();
    });

    test('页面公开，数据和图片需要登录', () async {
      expect((await get('/ppt', auth: false)).statusCode, 200);
      expect((await get('/ppt.js', auth: false)).statusCode, 200);
      expect((await get('/api/ppt', auth: false)).statusCode, 401);
      expect((await get('/api/ppt/decks/100', auth: false)).statusCode, 401);
      expect((await get('/ppt/img/100/1.jpg', auth: false)).statusCode, 401);
    });

    test('登录后可读取索引、课件和图片', () async {
      final index = await get('/api/ppt');
      expect(index.statusCode, 200);
      final body = object(jsonDecode(await utf8.decodeStream(index)));
      expect(body['courses'][0]['lessons'], hasLength(3));
      final deck = await get('/api/ppt/decks/100');
      expect(deck.statusCode, 200);
      await deck.drain<void>();
      final img = await get('/ppt/img/100/1.jpg');
      expect(img.statusCode, 200);
      expect(img.headers.contentType?.mimeType, 'image/jpeg');
      expect(img.headers.value('cache-control'), 'no-store');
      final bytes = await img.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(bytes, jpeg);
      expect((await get('/api/ppt/decks/999')).statusCode, 404);
      expect((await get('/ppt/img/100/..%2F..%2Fstate.json')).statusCode, 404);
      expect((await get('/ppt/img/100/99.jpg')).statusCode, 404);
    });

    test('相同课件 ID 的图片按网站账号隔离', () async {
      final other = await setup();
      try {
        other.h.engine.library = other.lib;
        await other.lib.sync();
        await accounts.setPassword('bob', 'correct-horse-battery');
        engines['bob'] = other.h.engine;
        final otherBytes = [...jpeg, 9, 10];
        await File(
          '${other.lib.root.path}/decks/100/1.jpg',
        ).writeAsBytes(otherBytes, flush: true);

        final req = await client.postUrl(
          Uri.parse('http://127.0.0.1:${server.port}/api/auth/login'),
        );
        req.headers.set('X-Ykt', '1');
        req.write(
          jsonEncode({'username': 'bob', 'password': 'correct-horse-battery'}),
        );
        final res = await req.close();
        await res.drain<void>();
        final aliceCookie = cookie!;
        cookie = res.headers['set-cookie']!.single.split(';').first;
        final bobImage = await get('/ppt/img/100/1.jpg');
        expect(
          await bobImage.fold<List<int>>([], (a, b) => a..addAll(b)),
          otherBytes,
        );

        cookie = aliceCookie;
        final aliceImage = await get('/ppt/img/100/1.jpg');
        expect(
          await aliceImage.fold<List<int>>([], (a, b) => a..addAll(b)),
          jpeg,
        );
      } finally {
        await other.h.engine.dispose();
      }
    });

    test('手动同步接口需要 X-Ykt 头', () async {
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.port}/api/ppt/sync'),
      );
      req.headers.set('Cookie', cookie!);
      final res = await req.close();
      expect(res.statusCode, 403);
      await res.drain<void>();
      final ok = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.port}/api/ppt/sync'),
      );
      ok
        ..headers.set('Cookie', cookie!)
        ..headers.set('X-Ykt', '1');
      final r2 = await ok.close();
      expect(r2.statusCode, 200);
      await r2.drain<void>();
    });
  });

  test('课件库根目录按预创建网站账号隔离', () async {
    final root = await Directory.systemTemp.createTemp('ykt_users_');
    final alice = await Harness.create(directory: '${root.path}/users/alice');
    final bob = await Harness.create(directory: '${root.path}/users/bob');
    try {
      await alice.engine.openLibrary();
      await bob.engine.openLibrary();
      expect(
        alice.engine.library!.root.path,
        endsWith('/users/alice/ppt/standard_u1'),
      );
      expect(
        bob.engine.library!.root.path,
        endsWith('/users/bob/ppt/standard_u1'),
      );
      expect(
        alice.engine.library!.root.path,
        isNot(bob.engine.library!.root.path),
      );
    } finally {
      await alice.engine.dispose();
      await bob.engine.dispose();
    }
  });
}
