import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';
import 'package:ykt_server/core/domain/models.dart';
import 'package:ykt_server/core/services/ai_answer.dart';
import 'package:ykt_server/engine.dart';
import 'package:ykt_server/store.dart';

import 'fakes.dart';

void main() {
  group('进入课堂', () {
    test('手动进入时签到、建立连接并同步考勤', () async {
      final h = await Harness.create();
      h.api.location = const LocationCheckin(signed: true, available: false);
      final room = await h.enter();
      expect(h.api.calls, contains('checkin:L1'));
      expect(h.connections.single.connected, isTrue);
      await until(() => room.attendance == '已签到');
    });

    test('开启自动进入时，刷新会自动进入正在上课的课堂', () async {
      final h = await Harness.create();
      h.engine.settings.autoEnter = true;
      await h.engine.refresh();
      await until(() => h.engine.rooms.containsKey('L1'));
      expect(h.api.calls.where((c) => c == 'checkin:L1'), hasLength(1));
      // A second poll must not check in again.
      await h.engine.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(h.api.calls.where((c) => c == 'checkin:L1'), hasLength(1));
    });

    test('自动进入时签到失败不会产生未处理异常', () async {
      final h = await Harness.create();
      h.engine.settings.autoEnter = true;
      final api = _FailingCheckinApi(h.api);
      h.engine.api = api;
      await h.engine.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.engine.rooms, isEmpty);
      expect(h.engine.logs.last.text, contains('进入课堂失败'));
    });

    test('关闭自动进入时只列出课堂，不签到', () async {
      final h = await Harness.create();
      await h.engine.refresh();
      expect(h.engine.liveLessons, hasLength(1));
      expect(h.engine.rooms, isEmpty);
      expect(h.api.calls.any((c) => c.startsWith('checkin')), isFalse);
    });

    test('未登录时不刷新', () async {
      final h = await Harness.create(loggedIn: false);
      await h.engine.refresh();
      expect(h.api.calls, isNot(contains('liveLessons')));
    });

    test('刷新返回 401 时退出登录并提示重新扫码', () async {
      final h = await Harness.create();
      h.api.liveError = const ApiFailure('登录已失效', 401);
      await h.engine.refresh();
      expect(h.engine.account, isNull);
      expect(h.engine.error, contains('重新扫码'));
      expect(h.api.calls, contains('logout'));
    });

    test('刷新遇到网络错误时保留登录', () async {
      final h = await Harness.create();
      h.api.liveError = const ApiFailure('无法连接雨课堂');
      await h.engine.refresh();
      expect(h.engine.account, isNotNull);
      expect(h.engine.error, contains('无法连接'));
    });
  });

  group('自动答题', () {
    test('单选题发布后按固定答案自动提交', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await until(() => h.api.submitted.containsKey('p1'));
      expect(h.api.submitted['p1'], ['A']);
      expect(room.questions['p1']!.status, '已作答');
      expect(room.questions['p1']!.submitted, isTrue);
    });

    test('多选题固定答案拆分为多个选项', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, unlock('p2'));
      await until(() => h.api.submitted.containsKey('p2'));
      expect(h.api.submitted['p2'], ['A', 'B']);
    });

    test('关闭自动提交时只准备答案，可手动提交', () async {
      final h = await Harness.create();
      h.engine.settings.autoSubmit = false;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await until(() => room.questions['p1']!.answer != null);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.api.submitted, isEmpty);
      expect(room.questions['p1']!.status, contains('手动提交'));
      await h.engine.submitManually('L1', 'p1');
      expect(h.api.submitted['p1'], ['A']);
    });

    test('关闭自动答题时不生成答案', () async {
      final h = await Harness.create();
      h.engine.settings.autoAnswer = false;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(room.questions['p1']!.answer, isNull);
      expect(h.api.submitted, isEmpty);
    });

    test('修改答案时校验选项，非法选项被拒绝', () async {
      final h = await Harness.create();
      h.engine.settings.autoSubmit = false;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await until(() => room.questions['p1']!.answer != null);
      expect(
        () => h.engine.setAnswer('L1', 'p1', 'Z'),
        throwsA(isA<ApiFailure>()),
      );
      await h.engine.setAnswer('L1', 'p1', 'C');
      await h.engine.submitManually('L1', 'p1');
      expect(h.api.submitted['p1'], ['C']);
      expect(
        () => h.engine.submitManually('L1', 'p1'),
        throwsA(isA<ApiFailure>()),
      );
    });

    test('已过期的题目不提交', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(
        room,
        unlock('p1', dt: nowMs() - 120000, limit: 30),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.api.submitted, isEmpty);
      expect(room.questions['p1']!.status, '作答已结束');
    });

    test('提交延迟内题目结束则取消提交', () async {
      final h = await Harness.create();
      h.engine.submitDelayMean = 1;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      await until(() => room.questions['p1']!.status.contains('秒后自动提交'));
      await h.engine.process(room, {'op': 'problemfinished', 'prob': 'p1'});
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(h.api.submitted, isEmpty);
      expect(room.questions['p1']!.status, '作答已结束');
    });

    test('提交延迟会被压缩到截止前 5 秒内', () async {
      final h = await Harness.create();
      h.engine.submitDelayMean = 30;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 6));
      await until(
        () => h.api.submitted.containsKey('p1'),
        timeout: const Duration(seconds: 3),
      );
    });

    test('课件中已有本人答案的题目不会重复提交', () async {
      final h = await Harness.create();
      h.api.decks['deck1'] = const Presentation(
        id: 'deck1',
        title: '第一章',
        slides: [
          Slide(
            id: 's2',
            index: 1,
            imageUrl: '',
            question: single,
            ownAnswer: AnswerRecord(
              problemId: 'p1',
              answer: ['B'],
              source: AnswerSource.server,
            ),
          ),
        ],
      );
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.api.submitted, isEmpty);
      expect(room.questions['p1']!.answerText, 'B');
      expect(room.questions['p1']!.status, '已作答');
    });

    test('时间线中的题目先确认时间，收到 probleminfo 后再作答', () async {
      final h = await Harness.create();
      final room = await h.enter();
      final dt = nowMs();
      await h.engine.process(room, {
        'op': 'hello',
        'timeline': [
          {'type': 'slide', 'pres': 'deck1', 'si': 2},
          {
            'type': 'problem',
            'prob': 'p1',
            'pres': 'deck1',
            'dt': dt,
            'limit': 60,
          },
        ],
      });
      expect(h.connections.single.requestedProblems, ['p1']);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.api.submitted, isEmpty);
      await h.engine.process(room, {
        'op': 'probleminfo',
        'problemid': 'p1',
        'dt': dt,
        'limit': 60,
        'now': nowMs(),
      });
      await until(() => h.api.submitted.containsKey('p1'));
    });

    test('通过连接回调串行处理事件', () async {
      final h = await Harness.create();
      final room = await h.enter();
      h.connections.single.emit(unlock('p1'));
      h.connections.single.emit(unlock('p2'));
      await until(() => h.api.submitted.length == 2);
      expect(room.questions.keys, containsAll(['p1', 'p2']));
    });

    test('找不到题干时记录错误而不崩溃', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, unlock('missing', pres: 'deck1'));
      expect(h.engine.logs.last.text, contains('找不到题干'));
      expect(h.engine.logs.last.ok, isFalse);
    });

    test('题目重新发布会丢弃上一轮的待提交答案', () async {
      final h = await Harness.create();
      h.engine.settings.autoSubmit = false;
      final room = await h.enter();
      final first = nowMs();
      await h.engine.process(room, unlock('p1', dt: first));
      await until(() => room.questions['p1']!.answer != null);
      final version = room.questions['p1']!.version;
      await h.engine.process(room, unlock('p1', dt: first + 1000));
      expect(room.questions['p1']!.version, version + 1);
    });

    test('课件更新后重新加载并请求时间线', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await h.engine.process(room, {
        'op': 'presentationupdated',
        'presentation': 'deck1',
      });
      expect(h.api.calls.where((c) => c == 'presentation:deck1'), hasLength(2));
      expect(h.connections.single.timelineRequests, 1);
    });
  });

  group('AI 答题', () {
    late HttpServer ai;
    late List<Json> requests;
    var reply = 'B';
    var failuresBeforeSuccess = 0;

    setUp(() async {
      requests = [];
      reply = 'B';
      failuresBeforeSuccess = 0;
      ai = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      ai.listen((r) async {
        final body = await utf8.decodeStream(r);
        r.response.headers.contentType = ContentType.json;
        if (r.uri.path == '/v1/models') {
          r.response.write(
            jsonEncode({
              'data': [
                {'id': 'model-a'},
                {'id': 'model-b'},
              ],
            }),
          );
        } else if (r.uri.path == '/v1/chat/completions') {
          requests.add(object(jsonDecode(body)));
          if (failuresBeforeSuccess > 0) {
            failuresBeforeSuccess--;
            r.response.statusCode = 500;
            r.response.write('{}');
          } else {
            r.response.write(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': reply},
                  },
                ],
              }),
            );
          }
        } else {
          r.response.statusCode = 404;
        }
        await r.response.close();
      });
    });

    tearDown(() => ai.close(force: true));

    Future<Harness> aiHarness() async {
      final h = await Harness.create();
      h.engine.settings
        ..answerMode = AnswerMode.ai
        ..baseUrl = 'http://127.0.0.1:${ai.port}/v1'
        ..apiKey = 'sk-test-123456'
        ..model = 'model-a'
        ..aiMaxRetries = 2
        ..aiRequestIntervalSeconds = 0;
      return h;
    }

    test('AI 返回的选项被解析并提交，提示词包含题干和选项', () async {
      final h = await aiHarness();
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await until(() => h.api.submitted.containsKey('p1'));
      expect(h.api.submitted['p1'], ['B']);
      final prompt = jsonEncode(requests.single);
      expect(prompt, contains('1+1=?'));
      expect(prompt, contains('A. 2'));
      expect(requests.single['model'], 'model-a');
    });

    test('AI 请求失败时自动重试', () async {
      final h = await aiHarness();
      failuresBeforeSuccess = 1;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await until(
        () => h.api.submitted.containsKey('p1'),
        timeout: const Duration(seconds: 6),
      );
      expect(requests, hasLength(2));
    });

    test('AI 答案无法匹配选项时不提交', () async {
      final h = await aiHarness();
      reply = '我不确定';
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      await until(() => room.questions['p1']!.status.contains('失败'));
      expect(h.api.submitted, isEmpty);
    });

    test('获取模型列表', () async {
      final h = await aiHarness();
      expect(await h.engine.aiModels(), ['model-a', 'model-b']);
    });

    test('获取模型时使用面板上未保存的 base_url，掩码 key 回退到已保存值', () async {
      final h = await Harness.create();
      h.engine.settings
        ..baseUrl = ''
        ..apiKey = 'sk-saved';
      expect(
        () => h.engine.aiModels(),
        throwsA(
          isA<ApiFailure>().having(
            (e) => e.message,
            'message',
            contains('base_url'),
          ),
        ),
      );
      final models = await h.engine.aiModels(
        baseUrl: 'http://127.0.0.1:${ai.port}',
        apiKey: '••••aved',
      );
      expect(models, ['model-a', 'model-b']);
      expect(h.engine.settings.baseUrl, isEmpty, reason: '获取模型不应修改已保存设置');
    });

    test('AI 请求使用配置的 HTTP 代理', () async {
      final seen = <Uri>[];
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      proxy.listen((r) async {
        seen.add(r.uri);
        r.response.headers.contentType = ContentType.json;
        r.response.write(
          jsonEncode({
            'data': [
              {'id': 'via-proxy'},
            ],
          }),
        );
        await r.response.close();
      });
      try {
        final models = await AiAnswerService(
          proxy: 'http://127.0.0.1:${proxy.port}',
        ).models(baseUrl: 'http://ai.invalid/v1', apiKey: 'test');
        expect(models, ['via-proxy']);
        expect(seen.single.toString(), 'http://ai.invalid/v1/models');
      } finally {
        await proxy.close(force: true);
      }
    });

    test('不带 /v1 的 base_url（如 https://api.deepseek.com）会补全为 /v1', () {
      expect(
        AiAnswerService.endpoint(
          'https://api.deepseek.com',
          'models',
        ).toString(),
        'https://api.deepseek.com/v1/models',
      );
      expect(
        AiAnswerService.endpoint(
          'https://api.deepseek.com/v1/',
          'chat/completions',
        ).toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
    });
  });

  group('位置签到与课堂结束', () {
    test('开启自动位置签到时使用服务端坐标提交', () async {
      final h = await Harness.create();
      h.engine.settings.autoLocationCheckin = true;
      final room = await h.enter();
      await h.engine.process(room, {'op': 'locationcheckinext'});
      await until(() => room.location.startsWith('已完成'));
      expect(h.api.calls, contains('locationSubmit:30.5,114.3'));
      expect(h.api.calls, contains('locationRound:L1'));
    });

    test('关闭自动位置签到时只提示不提交', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, {'op': 'locationcheckinext'});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.api.calls.any((c) => c.startsWith('locationSubmit')), isFalse);
      expect(room.location, '老师发起了位置签到');
    });

    test('已签到时不重复提交位置', () async {
      final h = await Harness.create();
      h.api.location = const LocationCheckin(signed: true, available: false);
      final room = await h.enter();
      await h.engine.locationCheckin(room);
      expect(room.location, '已完成位置签到');
      expect(h.api.calls.any((c) => c.startsWith('locationSubmit')), isFalse);
    });

    test('课堂结束时关闭连接并取消待提交的答案', () async {
      final h = await Harness.create();
      h.engine.submitDelayMean = 1;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      await until(() => room.questions['p1']!.status.contains('秒后自动提交'));
      await h.engine.process(room, {'op': 'lessonfinished'});
      expect(room.ended, isTrue);
      expect(h.connections.single.closed, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(h.api.submitted, isEmpty);
      // Events after the end are ignored.
      await h.engine.process(room, unlock('p2'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(room.questions['p2']!.question.dt, 0);
      expect(h.api.submitted, isEmpty);
    });

    test('其他课堂的消息被忽略', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, {...unlock('p1'), 'lessonid': 'OTHER'});
      expect(room.questions, isEmpty);
    });
  });

  group('账号与设置', () {
    test('扫码登录成功后恢复账号并开始刷新', () async {
      final h = await Harness.create(loggedIn: false);
      await h.engine.startQr();
      expect(h.engine.qrSvg, startsWith('<svg'));
      expect(h.engine.qrStatus, contains('扫码'));
      h.api.pollGate!.complete();
      await until(() => h.engine.account != null);
      expect(h.engine.qrStatus, isNull);
      await until(() => h.api.calls.contains('liveLessons'));
    });

    test('已登录时禁止切换服务端和重复扫码', () async {
      final h = await Harness.create();
      expect(() => h.engine.selectServer('hetang'), throwsA(isA<ApiFailure>()));
      expect(() => h.engine.startQr(), throwsA(isA<ApiFailure>()));
    });

    test('退出后可切换服务端，且服务端选择被持久化', () async {
      final h = await Harness.create();
      await h.enter();
      await h.engine.logout();
      expect(h.engine.rooms, isEmpty);
      expect(h.connections.single.closed, isTrue);
      await h.engine.selectServer('hetang');
      expect(h.engine.server, RainServer.hetang);
      expect(h.currentApi.server, RainServer.hetang);
      final reloaded = Store(h.store.file.parent.path);
      await reloaded.load();
      expect(reloaded.server, RainServer.hetang);
    });

    test('未知服务端被拒绝', () async {
      final h = await Harness.create(loggedIn: false);
      expect(() => h.engine.selectServer('nope'), throwsA(isA<ApiFailure>()));
    });

    test('设置视图隐藏 api_key，掩码值不会覆盖原密钥，数值被限制范围', () async {
      final h = await Harness.create();
      expect(h.engine.settings.baseUrl, defaultAiBaseUrl);
      await h.engine.updateSettings({
        'apiKey': 'sk-secret-abcd',
        'submitDelayMean': 99999,
        'submitDelaySigma': -5,
        'aiMaxRetries': -3,
        'unknownField': 'x',
      });
      final view = h.engine.settingsView();
      expect(view['apiKey'], '••••abcd');
      expect(jsonEncode(h.engine.snapshot()), isNot(contains('sk-secret')));
      expect(h.engine.submitDelayMean, 600);
      expect(h.engine.submitDelaySigma, 0);
      expect(view['submitDelayMean'], 600);
      expect(view.containsKey('autoSubmitDelaySeconds'), isFalse);
      expect(h.engine.settings.aiMaxRetries, 0);
      await h.engine.updateSettings({'apiKey': view['apiKey']});
      expect(h.engine.settings.apiKey, 'sk-secret-abcd');
      final reloaded = Store(h.store.file.parent.path);
      await reloaded.load();
      expect(reloaded.settings.apiKey, 'sk-secret-abcd');
    });
  });

  group('签到状态', () {
    test('上课期间以签到状态接口为准（课堂报告返回 500）', () async {
      final h = await Harness.create();
      h.api
        ..reportError = const ApiFailure('雨课堂请求失败（HTTP 500）', 500)
        ..location = const LocationCheckin(signed: true, available: false);
      final room = await h.enter();
      await until(() => room.attendance == '已签到');
      expect(room.attendanceSource, '签到状态接口');
      expect(room.attendanceCheckedAt, isNotNull);
    });

    test('需要位置签到时明确提示', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await until(() => room.attendance == '未签到（需位置签到）');
    });

    test('签到状态接口失败时回退到课堂报告', () async {
      final h = await Harness.create();
      h.api.locationError = const ApiFailure('网络错误');
      final room = await h.enter();
      await until(() => room.attendance == '已签到');
      expect(room.attendanceSource, '课堂报告');
    });

    test('两者都不可用时保持未同步并说明原因', () async {
      final h = await Harness.create();
      h.api
        ..locationError = const ApiFailure('网络错误')
        ..reportError = const ApiFailure('HTTP 500', 500);
      final room = await h.enter();
      await until(() => room.attendanceSource.isNotEmpty);
      expect(room.attendance, '签到状态未同步');
      expect(room.attendanceSource, contains('暂不提供'));
    });

    test('课堂结束后使用课堂报告', () async {
      final h = await Harness.create();
      h.api
        ..location = const LocationCheckin(signed: true, available: false)
        ..report = AttendanceStatus.unsigned;
      final room = await h.enter();
      await until(() => room.attendanceSource == '签到状态接口');
      await h.engine.process(room, {'op': 'lessonfinished'});
      await until(() => room.attendanceSource == '课堂报告');
      expect(room.attendance, '未签到');
    });
  });

  group('课件直播与时间', () {
    test('hello 设置当前页，翻页事件更新页码', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, {
        'op': 'hello',
        'presentation': 'deck1',
        'slideindex': 2,
        'timeline': [],
      });
      expect(room.currentPresentationId, 'deck1');
      expect(room.currentSlide, 1);
      await h.engine.process(room, {'op': 'slide', 'slideindex': 3});
      expect(room.currentSlide, 2);
      await h.engine.process(room, {
        'op': 'slidenav',
        'slide': {'pres': 'deck1', 'si': 1},
      });
      expect(room.currentSlide, 0);
      final deck = h.engine.snapshot()['rooms'][0]['deck'];
      expect(deck['current'], 0);
      expect(deck['slides'], hasLength(3));
      expect(deck['slides'][1]['question'], '单选题');
    });

    test('hello 没有 presentation 时取时间线中最后一页', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, {
        'op': 'hello',
        'timeline': [
          {'type': 'slide', 'pres': 'deck1', 'si': 1},
          {'type': 'slide', 'pres': 'deck1', 'si': 3},
        ],
      });
      expect(room.currentSlide, 2);
    });

    test('课堂结束后不再输出课件', () async {
      final h = await Harness.create();
      final room = await h.enter();
      await h.engine.process(room, {
        'op': 'hello',
        'presentation': 'deck1',
        'slideindex': 1,
      });
      await h.engine.process(room, {'op': 'lessonfinished'});
      expect(h.engine.snapshot()['rooms'][0]['deck'], isNull);
    });

    test('记录发布时间和作答时间', () async {
      final h = await Harness.create();
      final room = await h.enter();
      final dt = nowMs();
      await h.engine.process(room, unlock('p1', dt: dt));
      await until(() => h.api.submitted.containsKey('p1'));
      final q = h.engine.snapshot()['rooms'][0]['questions'].first;
      expect((q['publishedAt'] as int) - dt, lessThan(1000));
      expect(q['answeredAt'], greaterThanOrEqualTo(dt));
    });

    test('服务端已有答案时使用其提交时间', () async {
      final h = await Harness.create();
      h.api.decks['deck1'] = const Presentation(
        id: 'deck1',
        title: '第一章',
        slides: [
          Slide(
            id: 's2',
            index: 1,
            imageUrl: 'https://img/1.jpg',
            question: single,
            ownAnswer: AnswerRecord(
              problemId: 'p1',
              answer: ['C'],
              source: AnswerSource.server,
              submittedAt: 1700000000000,
            ),
          ),
        ],
      );
      final room = await h.enter();
      await h.engine.process(room, unlock('p1'));
      final q = h.engine.snapshot()['rooms'][0]['questions'].first;
      expect(q['answeredAt'], 1700000000000);
    });
  });

  group('设置变更作用于正在作答的题目', () {
    test('题目发布后再开启自动答题，会立即生成并提交答案', () async {
      final h = await Harness.create();
      h.engine.settings.autoAnswer = false;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      expect(room.questions['p1']!.status, '作答中（未开启自动答题）');
      await h.engine.updateSettings({'autoAnswer': true});
      await until(() => h.api.submitted.containsKey('p1'));
      expect(room.questions['p1']!.status, '已作答');
    });

    test('关闭自动提交会取消倒计时，只保留答案', () async {
      final h = await Harness.create();
      h.engine.submitDelayMean = 2;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      await until(() => room.questions['p1']!.status.contains('秒后自动提交'));
      await h.engine.updateSettings({'autoSubmit': false});
      await Future<void>.delayed(const Duration(milliseconds: 2300));
      expect(h.api.submitted, isEmpty);
      expect(room.questions['p1']!.answer, isNotNull);
      expect(room.questions['p1']!.status, contains('手动提交'));
    });

    test('保存无关设置不会重置已开始的倒计时', () async {
      final h = await Harness.create();
      h.engine.submitDelayMean = 1;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      await until(() => room.questions['p1']!.status.contains('秒后自动提交'));
      await Future<void>.delayed(const Duration(milliseconds: 600));
      h.engine.submitDelayMean = 60;
      await h.engine.updateSettings({'customPrompt': '新的提示词 {question}'});
      await until(
        () => h.api.submitted.containsKey('p1'),
        timeout: const Duration(seconds: 2),
      );
    });

    test('关闭自动答题会取消待提交的答案', () async {
      final h = await Harness.create();
      h.engine.submitDelayMean = 1;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      await until(() => room.questions['p1']!.status.contains('秒后自动提交'));
      await h.engine.updateSettings({'autoAnswer': false});
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(h.api.submitted, isEmpty);
    });

    test('已结束的课堂不受设置变更影响', () async {
      final h = await Harness.create();
      h.engine.settings.autoAnswer = false;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 120));
      await h.engine.process(room, {'op': 'lessonfinished'});
      await h.engine.updateSettings({'autoAnswer': true});
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(h.api.submitted, isEmpty);
    });
  });

  group('随机提交延迟', () {
    test('默认 μ=65、σ=10，样本均值和标准差符合正态分布', () async {
      final dir = await Directory.systemTemp.createTemp('ykt_delay_');
      final engine = Engine(Store(dir.path), random: Random(42));
      expect(engine.submitDelayMean, 65);
      expect(engine.submitDelaySigma, 10);
      const n = 20000;
      final xs = [
        for (var i = 0; i < n; i++) engine.sampleSubmitDelayMillis() / 1000,
      ];
      final mean = xs.reduce((a, b) => a + b) / n;
      final sd = sqrt(
        xs.map((x) => (x - mean) * (x - mean)).reduce((a, b) => a + b) / n,
      );
      expect(mean, closeTo(65, 0.3));
      expect(sd, closeTo(10, 0.3));
      // About 68% within one sigma.
      final within = xs.where((x) => (x - 65).abs() <= 10).length / n;
      expect(within, closeTo(0.6827, 0.015));
    });

    test('样本不会为负', () async {
      final dir = await Directory.systemTemp.createTemp('ykt_delay_');
      final engine = Engine(Store(dir.path), random: Random(7))
        ..submitDelayMean = 1
        ..submitDelaySigma = 10;
      for (var i = 0; i < 5000; i++) {
        expect(engine.sampleSubmitDelayMillis(), greaterThanOrEqualTo(0));
      }
    });

    test('每道题单独抽样，状态显示实际延迟', () async {
      final h = await Harness.create();
      h.engine
        ..submitDelayMean = 65
        ..submitDelaySigma = 10;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: -1));
      await h.engine.process(room, unlock('p2', limit: -1));
      await until(
        () => room.questions.values.every((q) => q.status.contains('秒后自动提交')),
      );
      final seconds = room.questions.values
          .map((q) => int.parse(RegExp(r'\d+').firstMatch(q.status)!.group(0)!))
          .toList();
      for (final s in seconds) {
        expect(s, inInclusiveRange(1, 200));
      }
      expect(h.api.submitted, isEmpty);
      await h.engine.process(room, {'op': 'lessonfinished'});
    });

    test('题目时限较短时仍在截止前 5 秒提交', () async {
      final h = await Harness.create();
      h.engine
        ..submitDelayMean = 65
        ..submitDelaySigma = 10;
      final room = await h.enter();
      await h.engine.process(room, unlock('p1', limit: 6));
      await until(
        () => h.api.submitted.containsKey('p1'),
        timeout: const Duration(seconds: 3),
      );
    });

    test('μ、σ 保存后重启仍然生效', () async {
      final h = await Harness.create();
      await h.engine.updateSettings({
        'submitDelayMean': 50,
        'submitDelaySigma': '8',
      });
      final reloaded = Store(h.store.file.parent.path);
      await reloaded.load();
      expect(reloaded.submitDelay, (mean: 50.0, sigma: 8.0));
      final engine = Engine(
        reloaded,
        startPoller: false,
        apiFactory: (server, _) => FakeApi(server),
      );
      await engine.start();
      expect(engine.submitDelayMean, 50);
      expect(engine.submitDelaySigma, 8);
    });
  });

  group('存储', () {
    test('Cookie 按服务端分别保存，清空后删除', () async {
      final dir = await Directory.systemTemp.createTemp('ykt_store_');
      final store = Store(dir.path);
      await store.setCookies(RainServer.standard, '["a=1"]');
      await store.setCookies(RainServer.hetang, '["b=2"]');
      expect(store.cookies(RainServer.standard), '["a=1"]');
      await store.setCookies(RainServer.standard, '[]');
      expect(store.cookies(RainServer.standard), isNull);
      expect(store.cookies(RainServer.hetang), '["b=2"]');
    });

    test('启动时有失效 Cookie 会清除会话', () async {
      final dir = await Directory.systemTemp.createTemp('ykt_store_');
      final store = Store(dir.path);
      await store.setCookies(
        RainServer.standard,
        '["sessionid=x; Domain=www.yuketang.cn"]',
      );
      final engine = Engine(
        store,
        startPoller: false,
        apiFactory: (server, _) => _ExpiredApi(server),
      );
      await engine.start();
      expect(engine.account, isNull);
      expect(engine.error, contains('恢复登录失败'));
      expect(store.cookies(RainServer.standard), isNull);
    });
  });
}

class _FailingCheckinApi extends FakeApi {
  _FailingCheckinApi(FakeApi base) : super(base.server) {
    userId = 'u1';
  }
  @override
  Future<ClassroomSession> checkin(String lessonId) async =>
      throw const ApiFailure('签到失败', 500);
}

class _ExpiredApi extends FakeApi {
  _ExpiredApi(super.server);
  @override
  Future<Account> profile() async =>
      throw const ApiFailure('雨课堂操作失败（50000）', 50000);
}
