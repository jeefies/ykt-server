import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A persisted panel session, keyed by the SHA-256 of its cookie token.
typedef AccountSession = ({String account, DateTime expires});

/// Panel account credentials and sessions stored in accounts.json.
///
/// Passwords are represented only by salted PBKDF2-HMAC-SHA256 hashes and
/// session tokens only by their SHA-256 hashes. Writes are atomic and serial
/// within each instance.
class Accounts {
  final File file;
  final _accounts = <String, _Credentials>{};
  var _sessions = <String, AccountSession>{};
  Future<void> _writes = Future.value();

  static const _iterations = 50000;
  static final _id = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$');
  static final _sessionHash = RegExp(r'^[0-9a-f]{64}$');
  static final _dummySalt = Uint8List.fromList(
    List.generate(16, (index) => index),
  );

  Accounts(String directory) : file = File('$directory/accounts.json');

  List<String> get ids => List.unmodifiable(_accounts.keys);

  Map<String, AccountSession> get sessions => Map.unmodifiable(_sessions);

  Future<void> load() async {
    if (!await file.exists()) {
      _accounts.clear();
      _sessions = {};
      return;
    }
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) {
      throw const FormatException('accounts.json must contain an object');
    }
    final accounts = decoded['accounts'];
    final sessions = decoded['sessions'];
    if (accounts is! List || sessions is! Map) {
      throw const FormatException(
        'accounts.json requires accounts and sessions',
      );
    }

    final loadedAccounts = <String, _Credentials>{};
    for (final value in accounts) {
      if (value is! Map) {
        throw const FormatException('Account entry must be an object');
      }
      final id = value['id'];
      if (id is! String || !_id.hasMatch(id)) {
        throw const FormatException('Account id is empty or invalid');
      }
      if (loadedAccounts.containsKey(id)) {
        throw FormatException('Duplicate account id: $id');
      }
      loadedAccounts[id] = _Credentials(
        salt: _decodeBytes(value['salt'], 'salt', 16),
        iterations: _readIterations(value['iterations']),
        hash: _decodeBytes(value['hash'], 'hash', 32),
      );
    }

    final loadedSessions = <String, AccountSession>{};
    for (final entry in sessions.entries) {
      final hash = entry.key;
      final value = entry.value;
      if (hash is! String || !_sessionHash.hasMatch(hash) || value is! Map) {
        throw const FormatException('Invalid session entry');
      }
      final account = value['account'];
      final expires = value['expires'];
      if (account is! String || !loadedAccounts.containsKey(account)) {
        throw const FormatException('Session refers to an unknown account');
      }
      if (expires is! int) {
        throw const FormatException('Session expiry must be epoch millis');
      }
      try {
        loadedSessions[hash] = (
          account: account,
          expires: DateTime.fromMillisecondsSinceEpoch(expires),
        );
      } on RangeError {
        throw const FormatException('Session expiry is out of range');
      }
    }

    _accounts
      ..clear()
      ..addAll(loadedAccounts);
    _sessions = loadedSessions;
  }

  Future<void> _save() {
    final snapshot = const JsonEncoder.withIndent('  ').convert({
      'accounts': [
        for (final entry in _accounts.entries) entry.value.toJson(entry.key),
      ],
      'sessions': {
        for (final entry in _sessions.entries)
          entry.key: {
            'account': entry.value.account,
            'expires': entry.value.expires.millisecondsSinceEpoch,
          },
      },
    });
    final next = _writes.catchError((Object _) {}).then((_) async {
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename(file.path);
    });
    _writes = next;
    return next;
  }

  /// Creates an account offline or changes its password. Other accounts and
  /// their sessions are left intact; only this account's sessions are revoked.
  Future<void> setPassword(String id, String password) {
    if (!_id.hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'Invalid account id');
    }
    final salt = _random(16);
    _accounts[id] = _Credentials(
      salt: salt,
      iterations: _iterations,
      hash: Uint8List.fromList(
        _pbkdf2(utf8.encode(password), salt, _iterations),
      ),
    );
    _sessions.removeWhere((_, session) => session.account == id);
    return _save();
  }

  /// Runs the KDF on a separate isolate so a login attempt never stalls
  /// classroom timers on the main event loop. Unknown ids perform the same KDF
  /// with a dummy salt to avoid making account enumeration trivial by timing.
  Future<bool> verifyPassword(String id, String password) async {
    final credentials = _accounts[id];
    final salt = credentials?.salt ?? _dummySalt;
    final rounds = credentials?.iterations ?? _iterations;
    final actual = await Isolate.run(
      () => _pbkdf2(utf8.encode(password), salt, rounds),
    );
    if (credentials == null) return false;
    final expected = credentials.hash;
    var diff = expected.length ^ actual.length;
    for (var i = 0; i < min(expected.length, actual.length); i++) {
      diff |= expected[i] ^ actual[i];
    }
    return diff == 0;
  }

  /// Replaces and persists all sessions. The returned snapshot from [sessions]
  /// can be copied, modified by WebServer, and passed back here.
  Future<void> setSessions(Map<String, AccountSession> sessions) {
    final replacement = <String, AccountSession>{};
    for (final entry in sessions.entries) {
      if (!_sessionHash.hasMatch(entry.key)) {
        throw ArgumentError.value(entry.key, 'sessions', 'Invalid token hash');
      }
      if (!_accounts.containsKey(entry.value.account)) {
        throw ArgumentError.value(
          entry.value.account,
          'sessions',
          'Unknown account',
        );
      }
      replacement[entry.key] = entry.value;
    }
    _sessions = replacement;
    return _save();
  }

  static String sessionHash(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  static String token() => base64UrlEncode(_random(32)).replaceAll('=', '');

  static Uint8List _decodeBytes(dynamic value, String field, int length) {
    if (value is! String) {
      throw FormatException('Account $field must be base64');
    }
    try {
      final bytes = base64Decode(value);
      if (bytes.length != length) {
        throw FormatException('Account $field has an invalid length');
      }
      return Uint8List.fromList(bytes);
    } on FormatException catch (error) {
      throw FormatException('Invalid account $field: ${error.message}');
    }
  }

  static int _readIterations(dynamic value) {
    if (value is! int || value <= 0) {
      throw const FormatException('Account iterations must be a positive int');
    }
    return value;
  }

  static Uint8List _random(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List.generate(length, (_) => random.nextInt(256)),
    );
  }

  static List<int> _pbkdf2(List<int> password, List<int> salt, int rounds) {
    final hmac = Hmac(sha256, password);
    var block = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
    final result = List<int>.from(block);
    for (var i = 1; i < rounds; i++) {
      block = hmac.convert(block).bytes;
      for (var j = 0; j < result.length; j++) {
        result[j] ^= block[j];
      }
    }
    return result;
  }
}

class _Credentials {
  final Uint8List salt;
  final int iterations;
  final Uint8List hash;

  const _Credentials({
    required this.salt,
    required this.iterations,
    required this.hash,
  });

  Map<String, Object> toJson(String id) => {
    'id': id,
    'salt': base64Encode(salt),
    'iterations': iterations,
    'hash': base64Encode(hash),
  };
}
