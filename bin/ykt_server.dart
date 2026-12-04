import 'dart:async';
import 'dart:io';

import '../lib/accounts.dart';
import '../lib/engine.dart';
import '../lib/store.dart';
import '../lib/web.dart';

/// Usage:
///   ykt_server --data /var/lib/ykt-server --port 8730
///   ykt_server --data /var/lib/ykt-server --user alice --set-password
void main(List<String> args) {
  runZonedGuarded(
    () => _main(args),
    // A missed async error must never take the classroom service down.
    (error, stack) => stderr.writeln('FAIL 未处理的错误：$error\n$stack'),
  );
}

Future<void> _main(List<String> args) async {
  String option(String name, String fallback) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  final dataDir = option('--data', '/var/lib/ykt-server');
  final port = int.parse(option('--port', '8730'));
  final aiProxy = Platform.environment['YKT_AI_PROXY'] ?? '';
  await Directory(dataDir).create(recursive: true);
  final accounts = Accounts(dataDir);
  await accounts.load();

  if (args.contains('--set-password')) {
    final user = option('--user', '');
    if (user.isEmpty) {
      stderr.writeln('请使用 --user <账号> 指定要预创建或修改密码的账号');
      exit(2);
    }
    stdout.write('账号 $user 的新密码：');
    final password = stdin.readLineSync()?.trim() ?? '';
    if (password.length < 10) {
      stderr.writeln('密码至少 10 位');
      exit(1);
    }
    await accounts.setPassword(user, password);
    stdout.writeln('\n账号密码已设置，重启服务后生效');
    exit(0);
  }
  if (accounts.ids.isEmpty) {
    stderr.writeln(
      '尚未预创建面板账号，请先运行：'
      'ykt_server --data $dataDir --user <账号> --set-password',
    );
    exit(2);
  }

  final engines = <String, Engine>{};
  try {
    for (final id in accounts.ids) {
      final directory = '$dataDir/users/$id';
      await Directory(directory).create(recursive: true);
      final store = Store(directory);
      await store.load();
      final engine = Engine(store, aiProxy: aiProxy);
      engines[id] = engine;
      await engine.start();
    }
    final server = await WebServer(
      Map.unmodifiable(engines),
      accounts,
      port,
    ).start();

    Future<void>? shutdown;
    void onSignal(ProcessSignal signal) {
      shutdown ??= () async {
        stdout.writeln('收到 $signal，正在退出');
        await server.close(force: true);
        for (final engine in engines.values) {
          try {
            await engine.dispose();
          } catch (e) {
            stderr.writeln('关闭课堂引擎失败：$e');
          }
        }
        exit(0);
      }();
      unawaited(shutdown!);
    }

    ProcessSignal.sigterm.watch().listen(onSignal);
    ProcessSignal.sigint.watch().listen(onSignal);
  } catch (_) {
    for (final engine in engines.values) {
      try {
        await engine.dispose();
      } catch (_) {}
    }
    rethrow;
  }
}
