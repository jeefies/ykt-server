import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:ykt_server/accounts.dart';

Map<String, Object> credential(String id) => {
  'id': id,
  'salt': base64Encode(List.generate(16, (index) => index)),
  'iterations': 50000,
  'hash': base64Encode(List.generate(32, (index) => index + 1)),
};

Map<String, Object> state({
  List<Object> accounts = const [],
  Map<String, Object> sessions = const {},
}) => {'accounts': accounts, 'sessions': sessions};

Future<void> writeState(Directory directory, Object value) =>
    File('${directory.path}/accounts.json').writeAsString(jsonEncode(value));

Future<Map<String, dynamic>> readState(Directory directory) async =>
    jsonDecode(await File('${directory.path}/accounts.json').readAsString())
        as Map<String, dynamic>;

void main() {
  late Directory directory;
  late Accounts accounts;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ykt_accounts_');
    accounts = Accounts(directory.path);
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('无文件时从空账号开始，离线创建后保留安全字段', () async {
    await accounts.load();
    expect(accounts.ids, isEmpty);
    expect(accounts.sessions, isEmpty);

    await accounts.setPassword('alice_1', 'correct horse battery staple');

    expect(accounts.ids, ['alice_1']);
    expect(
      await accounts.verifyPassword('alice_1', 'correct horse battery staple'),
      isTrue,
    );
    final data = await readState(directory);
    expect(data['accounts'], hasLength(1));
    expect(data['sessions'], isEmpty);
    final saved = (data['accounts']! as List).single as Map<String, dynamic>;
    expect(saved.keys, containsAll(['id', 'salt', 'iterations', 'hash']));
    expect(saved['id'], 'alice_1');
    expect(saved['iterations'], 50000);
    expect(base64Decode(saved['salt'] as String), hasLength(16));
    expect(base64Decode(saved['hash'] as String), hasLength(32));
    expect(File('${directory.path}/accounts.json.tmp').existsSync(), isFalse);
  });

  test('创建、改密和验证均持久化，未知及错误密码失败', () async {
    await accounts.load();
    await accounts.setPassword('alice', 'first password');
    expect(await accounts.verifyPassword('alice', 'wrong password'), isFalse);
    expect(await accounts.verifyPassword('nobody', 'first password'), isFalse);
    expect(accounts.ids, ['alice']);

    final before = await readState(directory);
    await accounts.setPassword('alice', 'second password');
    final after = await readState(directory);
    expect(after['accounts'][0]['salt'], isNot(before['accounts'][0]['salt']));
    expect(after['accounts'][0]['hash'], isNot(before['accounts'][0]['hash']));

    final reopened = Accounts(directory.path);
    await reopened.load();
    expect(await reopened.verifyPassword('alice', 'first password'), isFalse);
    expect(await reopened.verifyPassword('alice', 'second password'), isTrue);
  });

  test('改密只撤销该账号会话，不影响其他账号', () async {
    await accounts.load();
    await accounts.setPassword('alice', 'alice old');
    await accounts.setPassword('bob', 'bob password');
    final aliceToken = Accounts.token();
    final bobToken = Accounts.token();
    await accounts.setSessions({
      Accounts.sessionHash(aliceToken): (
        account: 'alice',
        expires: DateTime.fromMillisecondsSinceEpoch(1000),
      ),
      Accounts.sessionHash(bobToken): (
        account: 'bob',
        expires: DateTime.fromMillisecondsSinceEpoch(2000),
      ),
    });

    await accounts.setPassword('alice', 'alice new');

    expect(accounts.sessions, hasLength(1));
    expect(accounts.sessions.values.single.account, 'bob');
    expect(await accounts.verifyPassword('alice', 'alice old'), isFalse);
    expect(await accounts.verifyPassword('alice', 'alice new'), isTrue);
    expect(await accounts.verifyPassword('bob', 'bob password'), isTrue);
    final reopened = Accounts(directory.path);
    await reopened.load();
    expect(reopened.sessions.keys, [Accounts.sessionHash(bobToken)]);
  });

  test('会话读写持久化且 token 只以 SHA-256 保存', () async {
    await accounts.load();
    await accounts.setPassword('alice', 'private password');
    final token = Accounts.token();
    final other = Accounts.token();
    final expires = DateTime.fromMillisecondsSinceEpoch(1893456000000);
    expect(token, isNot(other));
    expect(token, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(
      Accounts.sessionHash(token),
      sha256.convert(utf8.encode(token)).toString(),
    );

    await accounts.setSessions({
      Accounts.sessionHash(token): (account: 'alice', expires: expires),
    });
    final reopened = Accounts(directory.path);
    await reopened.load();
    expect(reopened.sessions, hasLength(1));
    final session = reopened.sessions[Accounts.sessionHash(token)]!;
    expect(session.account, 'alice');
    expect(
      session.expires.millisecondsSinceEpoch,
      expires.millisecondsSinceEpoch,
    );

    final text = await File('${directory.path}/accounts.json').readAsString();
    expect(text, isNot(contains('private password')));
    expect(text, isNot(contains(token)));
    expect(text, contains(Accounts.sessionHash(token)));
  });

  test('会话集合替换、拒绝无效输入并串行完成并发写入', () async {
    await accounts.load();
    await accounts.setPassword('alice', 'password');
    expect(
      () => accounts.setSessions({
        'not-a-hash': (account: 'alice', expires: DateTime.now()),
      }),
      throwsArgumentError,
    );
    expect(
      () => accounts.setSessions({
        Accounts.sessionHash('token'): (
          account: 'missing',
          expires: DateTime.now(),
        ),
      }),
      throwsArgumentError,
    );

    final writes = <Future<void>>[];
    for (var i = 0; i < 6; i++) {
      writes.add(
        accounts.setSessions({
          Accounts.sessionHash('token-$i'): (
            account: 'alice',
            expires: DateTime.fromMillisecondsSinceEpoch(i),
          ),
        }),
      );
    }
    await Future.wait(writes);
    expect(accounts.sessions.keys, [Accounts.sessionHash('token-5')]);
    final reopened = Accounts(directory.path);
    await reopened.load();
    expect(reopened.sessions.keys, [Accounts.sessionHash('token-5')]);
    expect(File('${directory.path}/accounts.json.tmp').existsSync(), isFalse);
  });

  test('setPassword 拒绝非法账号 id', () async {
    await accounts.load();
    for (final id in ['', '_alice', '-alice', 'a/b', 'a' * 65]) {
      expect(() => accounts.setPassword(id, 'password'), throwsArgumentError);
    }
    expect(accounts.ids, isEmpty);
    expect(await File('${directory.path}/accounts.json').exists(), isFalse);
  });

  test('load 拒绝非法 JSON 结构和空、重复、非法 id', () async {
    await File('${directory.path}/accounts.json').writeAsString('{');
    await expectLater(accounts.load(), throwsFormatException);

    final invalid = <Object>[
      <Object>[],
      {'accounts': {}, 'sessions': <String, Object>{}},
      {'accounts': <Object>[]},
      state(accounts: [credential('')]),
      state(accounts: [credential('_alice')]),
      state(accounts: [credential('a/b')]),
      state(accounts: [credential('a' * 65)]),
      state(accounts: [credential('alice'), credential('alice')]),
      state(accounts: [<String, Object>{}]),
    ];
    for (final value in invalid) {
      await writeState(directory, value);
      final candidate = Accounts(directory.path);
      await expectLater(
        candidate.load(),
        throwsFormatException,
        reason: jsonEncode(value),
      );
    }
  });

  test('load 拒绝损坏的盐、哈希和 iterations', () async {
    final cases = <String, Map<String, Object?>>{
      'missing salt': {
        'id': 'alice',
        'iterations': 50000,
        'hash': credential('alice')['hash'],
      },
      'bad salt': {...credential('alice'), 'salt': '%%%'},
      'short salt': {
        ...credential('alice'),
        'salt': base64Encode([1, 2]),
      },
      'missing hash': {
        'id': 'alice',
        'iterations': 50000,
        'salt': credential('alice')['salt'],
      },
      'bad hash': {...credential('alice'), 'hash': 'not base64!'},
      'short hash': {
        ...credential('alice'),
        'hash': base64Encode([1, 2]),
      },
      'string iterations': {...credential('alice'), 'iterations': '50000'},
      'zero iterations': {...credential('alice'), 'iterations': 0},
      'negative iterations': {...credential('alice'), 'iterations': -1},
    };
    for (final entry in cases.entries) {
      await writeState(directory, state(accounts: [entry.value]));
      final candidate = Accounts(directory.path);
      await expectLater(
        candidate.load(),
        throwsFormatException,
        reason: entry.key,
      );
    }
  });

  test('load 拒绝不存在账号的会话及损坏会话字段', () async {
    final hash = Accounts.sessionHash('token');
    final invalid = <Map<String, Object>>[
      {
        hash: {'account': 'missing', 'expires': 1},
      },
      {
        'bad': {'account': 'alice', 'expires': 1},
      },
      {
        hash: {'account': 'alice', 'expires': '1'},
      },
      {
        hash: {'account': 'alice'},
      },
      {
        hash: {'expires': 1},
      },
    ];
    for (final sessions in invalid) {
      await writeState(
        directory,
        state(accounts: [credential('alice')], sessions: sessions),
      );
      final candidate = Accounts(directory.path);
      await expectLater(candidate.load(), throwsFormatException);
    }
  });
}
