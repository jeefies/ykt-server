import 'dart:async';
import 'dart:io';

import '../lib/engine.dart';
import '../lib/store.dart';
import '../lib/web.dart';

/// Usage:
///   ykt_server --data /var/lib/ykt-server --port 8730
///   ykt_server --data /var/lib/ykt-server --set-password   (reads stdin)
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
  await Directory(dataDir).create(recursive: true);
  final store = Store(dataDir);
  await store.load();

  if (args.contains('--set-password')) {
    stdout.write('新面板密码：');
    final password = stdin.readLineSync()?.trim() ?? '';
    if (password.length < 10) {
      stderr.writeln('密码至少 10 位');
      exit(1);
    }
    await store.setPassword(password);
    stdout.writeln('\n面板密码已设置');
    exit(0);
  }
  if (!store.hasPassword) {
    stderr.writeln('尚未设置面板密码，请先运行：ykt_server --data $dataDir --set-password');
    exit(2);
  }

  final engine = Engine(store);
  await engine.start();
  final server = await WebServer(engine, store, port).start();

  Future<void> shutdown(ProcessSignal signal) async {
    engine.log('收到 $signal，正在退出');
    await engine.dispose();
    await server.close(force: true);
    exit(0);
  }

  ProcessSignal.sigterm.watch().listen(shutdown);
  ProcessSignal.sigint.watch().listen(shutdown);
}
