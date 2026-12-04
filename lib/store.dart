import 'dart:convert';
import 'dart:io';

import 'core/domain/models.dart';

/// Single JSON file holding the Rain session and settings.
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
}
