import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'core/domain/models.dart';

/// Single JSON file holding the Rain session, settings and panel password.
/// The systemd unit sets UMask=0077 so the file is only readable by its owner.
class Store {
  final File file;
  Json _data = {};
  Future<void> _writes = Future.value();

  Store(String directory) : file = File('$directory/state.json');

  Future<void> load() async {
    if (await file.exists()) {
      _data = object(jsonDecode(await file.readAsString()));
    }
  }

  Future<void> _save() {
    final snapshot = const JsonEncoder.withIndent('  ').convert(_data);
    final next = _writes.catchError((Object _) {}).then((_) async {
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(snapshot, flush: true);
      await temp.rename(file.path);
    });
    _writes = next;
    return next;
  }

  RainServer get server => RainServer.fromName(_data['server'] as String?);
  Future<void> setServer(RainServer value) {
    _data['server'] = value.name;
    return _save();
  }

  String? cookies(RainServer server) {
    final value = object(_data['cookies'])[server.name];
    return value is String && value.isNotEmpty ? value : null;
  }

  Future<void> setCookies(RainServer server, String? value) {
    final all = object(_data['cookies']);
    if (value == null || value == '[]') {
      all.remove(server.name);
    } else {
      all[server.name] = value;
    }
    _data['cookies'] = all;
    return _save();
  }

  AppSettings get settings => AppSettings.fromJson(object(_data['settings']));
  Future<void> setSettings(AppSettings value) {
    _data['settings'] = value.toJson();
    return _save();
  }

  /// Server-only automatic submit delay: normal distribution in seconds.
  ({double mean, double sigma}) get submitDelay {
    final json = object(_data['submitDelay']);
    final mean = json['mean'], sigma = json['sigma'];
    return (
      mean: mean is num ? mean.toDouble() : 65,
      sigma: sigma is num ? sigma.toDouble() : 10,
    );
  }

  Future<void> setSubmitDelay(double mean, double sigma) {
    _data['submitDelay'] = {'mean': mean, 'sigma': sigma};
    return _save();
  }

  /// Panel sessions keyed by SHA-256 of the cookie token, so a leaked state
  /// file does not yield usable cookies. Values are expiry epoch millis.
  Map<String, int> get panelSessions => {
    for (final e in object(_data['panelSessions']).entries)
      if (e.value is num) e.key: (e.value as num).toInt(),
  };

  Future<void> setPanelSessions(Map<String, int> sessions) {
    _data['panelSessions'] = sessions;
    return _save();
  }

  static String sessionHash(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  bool get hasPassword => object(_data['panel'])['hash'] is String;

  Future<void> setPassword(String password) {
    final salt = _random(16);
    const iterations = 50000;
    _data['panel'] = {
      'salt': base64Encode(salt),
      'iterations': iterations,
      'hash': base64Encode(_pbkdf2(utf8.encode(password), salt, iterations)),
    };
    _data.remove('panelSessions');
    return _save();
  }

  /// Runs the KDF on a separate isolate so a login attempt never stalls
  /// classroom timers on the main event loop.
  Future<bool> verifyPassword(String password) async {
    final panel = object(_data['panel']);
    if (panel['hash'] is! String) return false;
    final expected = base64Decode(panel['hash'] as String);
    final salt = base64Decode(str(panel['salt']));
    final rounds = integer(panel['iterations'], 50000);
    final actual = await Isolate.run(
      () => _pbkdf2(utf8.encode(password), salt, rounds),
    );
    var diff = expected.length ^ actual.length;
    for (var i = 0; i < min(expected.length, actual.length); i++) {
      diff |= expected[i] ^ actual[i];
    }
    return diff == 0;
  }

  static Uint8List _random(int length) {
    final random = Random.secure();
    return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
  }

  static String token() => base64UrlEncode(_random(32)).replaceAll('=', '');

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
