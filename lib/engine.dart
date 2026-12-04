import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:math' as math show log;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:qr/qr.dart';

import 'core/data/live_connection.dart';
import 'core/data/rain_api.dart';
import 'core/domain/models.dart';
import 'core/services/ai_answer.dart';
import 'library.dart';
import 'store.dart';

class LogEntry {
  final DateTime at = DateTime.now();
  final bool ok;
  final String text;
  LogEntry(this.text, this.ok);
  Json toJson() => {'at': at.toIso8601String(), 'ok': ok, 'text': text};
}

class QuestionState {
  Question question;
  String presentationId;
  int slideIndex;
  String status = '等待作答时间';
  dynamic answer;
  String? answerText;
  bool submitted = false, closed = false, preparing = false, submitting = false;
  int version = 0;
  Timer? submitTimer, closeTimer;
  DateTime? answeredAt;
  QuestionState(this.question, this.presentationId, this.slideIndex);
}

class LiveRoom {
  final Lesson lesson;
  final ClassroomSession session;
  LiveConnection? connection;
  String status = '正在进入课堂', attendance = '签到状态未同步', location = '';
  String attendanceSource = '';
  DateTime? attendanceCheckedAt;
  bool ended = false;
  DateTime? endedAt;
  final presentations = <String, Presentation>{};
  final questions = <String, QuestionState>{};
  Future<void> queue = Future.value();

  /// Slide the teacher is presenting; index is 0-based into the deck.
  String? currentPresentationId;
  int currentSlide = -1;
  DateTime? slideChangedAt;
  LiveRoom(this.lesson, this.session);
}

/// Headless counterpart of AppController: one account, automated classrooms.
class Engine {
  final Store store;
  late RainServer server;
  late RainApi api;
  late AppSettings settings;
  double submitDelayMean = 65, submitDelaySigma = 10;
  final Random random;
  final AiAnswerService ai;
  final _images = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      responseType: ResponseType.bytes,
    ),
  );
  Account? account;
  String? error;
  List<Lesson> liveLessons = [];
  final rooms = <String, LiveRoom>{};
  final logs = <LogEntry>[];
  final _entering = <String>{};
  Timer? _poller;
  bool _refreshing = false;
  int _generation = 0;
  DateTime? lastRefresh;

  // QR login state.
  int _qrGeneration = 0;
  String? qrSvg, qrImage, qrStatus;
  DateTime? qrExpiresAt;

  /// Test seams: replace the Rain HTTP client and classroom socket.
  final RainApi Function(RainServer server, Store store)? apiFactory;
  final LiveConnection Function(
    ClassroomSession session,
    void Function(Json event) onEvent,
    void Function(String status) onStatus,
  )?
  connectionFactory;
  final bool startPoller;

  Engine(
    this.store, {
    this.apiFactory,
    this.connectionFactory,
    this.startPoller = true,
    String? aiProxy,
    Random? random,
  }) : random = random ?? Random.secure(),
       ai = AiAnswerService(proxy: aiProxy);

  void log(String text, {bool ok = true}) {
    logs.add(LogEntry(text, ok));
    if (logs.length > 400) logs.removeRange(0, logs.length - 400);
    // ignore: avoid_print
    print('${ok ? 'INFO' : 'FAIL'} $text');
  }

  RainApi _makeApi(RainServer target) =>
      apiFactory?.call(target, store) ??
      RainApi(
        server: target,
        onCookiesChanged: (cookies) => store.setCookies(target, cookies),
      );

  Future<void> start() async {
    server = store.server;
    settings = store.settings;
    final delay = store.submitDelay;
    submitDelayMean = delay.mean;
    submitDelaySigma = delay.sigma;
    api = _makeApi(server);
    final cookies = store.cookies(server);
    if (cookies != null) {
      try {
        await api.restoreCookies(cookies);
        account = await api.profile();
        log('已恢复登录：${account!.name}（${server.label}）');
        await openLibrary();
      } catch (e) {
        error = '恢复登录失败：$e';
        log(error!, ok: false);
        if (e is ApiFailure && e.code != null && e.code != 0) {
          await _dropSession();
        }
      }
    }
    if (startPoller) {
      _poller = Timer.periodic(const Duration(seconds: 25), (_) => refresh());
      unawaited(refresh());
    }
  }

  Future<void> _dropSession() async {
    await api.logout();
    await store.setCookies(server, null);
    account = null;
  }

  // ---------------------------------------------------------------- account

  Future<void> selectServer(String name) async {
    if (account != null) throw const ApiFailure('请先退出当前账号，再切换雨课堂服务端');
    final next = RainServer.fromName(name);
    if (next.name != name) throw const ApiFailure('未知的服务端');
    cancelQr();
    server = next;
    api = _makeApi(server);
    await store.setServer(server);
    log('已切换服务端：${server.label}');
  }

  Future<void> startQr() async {
    if (account != null) throw const ApiFailure('已登录，无需扫码');
    final generation = ++_qrGeneration;
    qrStatus = '正在获取二维码';
    qrSvg = qrImage = null;
    final data = await api.createQr();
    if (generation != _qrGeneration) return;
    final content = str(data['qrContent']);
    final image = str(data['qrImage']);
    qrSvg = content.isNotEmpty ? _svg(content) : null;
    qrImage = qrSvg == null && image.isNotEmpty
        ? (image.startsWith('http') || image.startsWith('data:')
              ? image
              : 'data:image/png;base64,$image')
        : null;
    final seconds = integer(data['expireSeconds'] ?? data['expiresIn'], 120);
    qrExpiresAt = DateTime.now().add(Duration(seconds: seconds));
    qrStatus = '请用微信扫码并确认登录';
    unawaited(_pollQr(generation, str(data['token'])));
  }

  Future<void> _pollQr(int generation, String token) async {
    while (generation == _qrGeneration) {
      if (DateTime.now().isAfter(qrExpiresAt!)) {
        qrStatus = '二维码已过期，请刷新';
        qrSvg = qrImage = null;
        return;
      }
      try {
        await api.pollQr(token);
        if (generation != _qrGeneration) return;
        account = await api.profile();
        _generation++;
        error = null;
        qrSvg = qrImage = qrStatus = null;
        log('登录成功：${account!.name}（${server.label}）');
        await openLibrary();
        unawaited(refresh());
        return;
      } catch (e) {
        if (generation != _qrGeneration) return;
        if (e is ApiFailure && e.code == 50001) {
          qrStatus = '二维码已过期，请刷新';
          qrSvg = qrImage = null;
          return;
        }
        // Long-poll timeouts are expected while waiting for the scan.
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  void cancelQr() {
    _qrGeneration++;
    api.cancelLogin();
    qrSvg = qrImage = qrStatus = null;
  }

  String _svg(String data) {
    final code = QrCode.fromData(
      data: data,
      errorCorrectLevel: QrErrorCorrectLevel.M,
    );
    final image = QrImage(code);
    final n = code.moduleCount;
    final path = StringBuffer();
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (image.isDark(y, x)) path.write('M${x + 4} ${y + 4}h1v1h-1z');
      }
    }
    final size = n + 8;
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $size $size" '
        'shape-rendering="crispEdges"><rect width="$size" height="$size" '
        'fill="#fff"/><path d="$path" fill="#000"/></svg>';
  }

  Future<void> logout() async {
    _generation++;
    cancelQr();
    for (final room in rooms.values) {
      _closeRoom(room);
    }
    rooms.clear();
    liveLessons = [];
    await _dropSession();
    error = null;
    _libraryTimer?.cancel();
    library = null;
    log('已退出登录');
  }

  // ---------------------------------------------------------------- polling

  Future<void> refresh() async {
    if (account == null || _refreshing) return;
    _refreshing = true;
    final generation = _generation;
    try {
      final lessons = await api.liveLessons();
      if (generation != _generation) return;
      liveLessons = lessons;
      lastRefresh = DateTime.now();
      error = null;
      final ids = lessons.map((l) => l.id).toSet();
      for (final lesson in lessons) {
        if (!rooms.containsKey(lesson.id) && settings.autoEnter) {
          // enter() already logs failures; the next poll retries.
          unawaited(enter(lesson.id).catchError((Object _) {}));
        }
      }
      rooms.removeWhere((id, room) {
        final stale =
            room.ended &&
            !ids.contains(id) &&
            DateTime.now().difference(room.endedAt!) > const Duration(hours: 2);
        return stale;
      });
      for (final room in rooms.values) {
        if (!room.ended) unawaited(_syncAttendance(room));
      }
    } catch (e) {
      if (generation != _generation) return;
      error = '刷新课堂失败：$e';
      log(error!, ok: false);
      if (e is ApiFailure && e.code == 401) {
        await logout();
        error = '登录已失效，请重新扫码登录';
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> enter(String lessonId) async {
    if (account == null) throw const ApiFailure('请先登录', 401);
    final existing = rooms[lessonId];
    if (existing != null && !existing.ended) return;
    if (!_entering.add(lessonId)) return;
    final generation = _generation;
    try {
      final lesson = liveLessons.firstWhere(
        (l) => l.id == lessonId,
        orElse: () => throw const ApiFailure('该课堂不在正在上课列表中'),
      );
      final session = await api.checkin(lesson.id);
      if (generation != _generation) return;
      final room = LiveRoom(lesson, session);
      rooms[lesson.id] = room;
      log('已进入课堂并签到：${lesson.title}');
      void onStatus(String status) {
        if (!room.ended) room.status = status;
      }

      void onEvent(Json event) {
        if (room.ended && event['op'] != 'hello') return;
        room.queue = room.queue.then((_) => process(room, event)).catchError((
          Object e,
        ) {
          log('${lesson.title}：处理 ${event['op']} 失败：$e', ok: false);
        });
      }

      room.connection =
          connectionFactory?.call(session, onEvent, onStatus) ??
          LiveConnection(session, onEvent: onEvent, onStatus: onStatus);
      unawaited(room.connection!.connect());
      unawaited(_syncAttendance(room));
    } catch (e) {
      log('进入课堂失败：$e', ok: false);
      rethrow;
    } finally {
      _entering.remove(lessonId);
    }
  }

  /// Mirrors the app: during class the classroom report is unavailable
  /// (HTTP 500 / LESSON_ON), so the check-in eligibility endpoint's explicit
  /// `signed` flag is the primary evidence; the report is used after class.
  Future<void> _syncAttendance(LiveRoom room) async {
    void set(String value, String source) {
      room
        ..attendance = value
        ..attendanceSource = source
        ..attendanceCheckedAt = DateTime.now();
    }

    if (!room.ended) {
      try {
        final status = await api.locationStatus(room.session);
        if (status.signed) return set('已签到', '签到状态接口');
        if (status.available) return set('未签到（需位置签到）', '签到状态接口');
        return set('未签到', '签到状态接口');
      } catch (_) {
        /* Fall back to the classroom report below. */
      }
    }
    try {
      final status = await api.attendance(room.lesson);
      if (status != AttendanceStatus.unknown) {
        return set(status.label, '课堂报告');
      }
    } catch (_) {
      /* Informational; the next poll retries. */
    }
    if (room.attendanceCheckedAt == null) {
      room.attendanceSource = '上课期间雨课堂暂不提供签到记录';
    }
  }

  void _closeRoom(LiveRoom room) {
    room.ended = true;
    room.endedAt = DateTime.now();
    for (final q in room.questions.values) {
      q.submitTimer?.cancel();
      q.closeTimer?.cancel();
    }
    unawaited(room.connection?.close() ?? Future.value());
  }

  // ---------------------------------------------------------------- events

  Future<void> process(LiveRoom room, Json event) async {
    if (room.ended) return;
    final op = str(event['op']);
    if (event['lessonid'] != null && str(event['lessonid']) != room.lesson.id) {
      return;
    }
    if (op == 'lessonfinished' ||
        op == 'hello' && event['message'] == 'lesson finished') {
      room.status = '课堂已结束';
      _closeRoom(room);
      log('课堂已结束：${room.lesson.title}');
      if (startPoller) {
        Timer(const Duration(minutes: 3), () {
          unawaited(
            syncLibrary(
              onlyLessons: {room.lesson.id},
            ).catchError((Object _) {}),
          );
        });
      }
      unawaited(_syncAttendance(room));
      return;
    }
    switch (op) {
      case 'hello' || 'showpresentation':
        final timeline = array(event['timeline']).map(object).toList();
        var id = str(event['presentation']);
        var index = integer(event['slideindex'], 1) - 1;
        if (id.isEmpty) {
          for (final entry in timeline.reversed) {
            if (entry['type'] == 'slide' && str(entry['pres']).isNotEmpty) {
              id = str(entry['pres']);
              index = integer(entry['si'], 1) - 1;
              break;
            }
          }
        }
        if (id.isNotEmpty) {
          await _loadPresentation(room, id);
          _showSlide(room, id, index);
        }
        for (final entry in timeline) {
          if (entry['type'] == 'problem') {
            await _unlock(room, entry, fromTimeline: true);
          }
        }
      case 'slide' || 'slidenav':
        final slide = object(event['slide']);
        final index =
            integer(op == 'slide' ? event['slideindex'] : slide['si'], 1) - 1;
        final id = firstText([
          event['presentation'],
          slide['pres'],
          room.currentPresentationId,
        ]);
        if (id.isNotEmpty) {
          await _loadPresentation(room, id);
          _showSlide(room, id, index);
        }
      case 'unlockproblem':
        await _unlock(room, object(event['problem']));
      case 'problemfinished':
        _finish(room, str(event['prob']), '作答已结束');
      case 'probleminfo':
        _applyTiming(room, str(event['problemid']), event);
      case 'fetchtimeline':
        for (final entry in array(event['timeline']).map(object)) {
          if (entry['type'] == 'problem') {
            await _unlock(room, entry, fromTimeline: true);
          }
        }
      case 'presentationupdated' || 'presentationcreated':
        final id = str(event['presentation']);
        if (id.isNotEmpty) {
          room.presentations.remove(id);
          await _loadPresentation(room, id);
          room.connection?.requestTimeline();
        }
      case 'extendtime':
        final data = object(event['problem']);
        _applyTiming(room, str(data['prob']), data);
      case 'locationcheckinext':
        api.locationRoundChanged(room.lesson.id);
        room.location = '老师发起了位置签到';
        log('${room.lesson.title}：老师发起了位置签到');
        if (settings.autoLocationCheckin) unawaited(locationCheckin(room));
      case 'locationcheckinend':
        api.locationRoundChanged(room.lesson.id);
        if (!room.location.startsWith('已完成')) room.location = '位置签到已结束';
        unawaited(_syncAttendance(room));
    }
  }

  void _showSlide(LiveRoom room, String id, int index) {
    if (room.currentPresentationId == id && room.currentSlide == index) return;
    room
      ..currentPresentationId = id
      ..currentSlide = max(0, index)
      ..slideChangedAt = DateTime.now();
  }

  Future<void> _loadPresentation(LiveRoom room, String id) async {
    if (room.presentations.containsKey(id)) return;
    final deck = await api.presentation(
      room.lesson.id,
      id,
      session: room.session,
    );
    room.presentations[id] = deck;
    for (var i = 0; i < deck.slides.length; i++) {
      final slide = deck.slides[i];
      final question = slide.question;
      if (question == null || question.id.isEmpty) continue;
      final state = room.questions[question.id];
      if (state == null) {
        room.questions[question.id] = QuestionState(question, id, i);
      } else {
        final old = state.question;
        state
          ..question = old.dt > 0
              ? question.launched(
                  old.dt,
                  old.limit,
                  serverOffsetMillis: old.serverOffsetMillis,
                )
              : question
          ..presentationId = id
          ..slideIndex = i;
      }
      if (slide.ownAnswer != null) {
        final state = room.questions[question.id]!;
        state.submitted = true;
        state.answer ??= slide.ownAnswer!.answer;
        state.answerText ??= _render(slide.ownAnswer!.answer);
        final at = slide.ownAnswer!.submittedAt;
        if (state.answeredAt == null && at > 0) {
          state.answeredAt = DateTime.fromMillisecondsSinceEpoch(at);
        }
        state.status = '已作答';
      }
    }
  }

  Future<void> _unlock(
    LiveRoom room,
    Json data, {
    bool fromTimeline = false,
  }) async {
    final id = str(data['prob']);
    if (id.isEmpty) return;
    if (!room.questions.containsKey(id) && str(data['pres']).isNotEmpty) {
      await _loadPresentation(room, str(data['pres']));
    }
    final state = room.questions[id];
    if (state == null) {
      log('${room.lesson.title}：收到题目 $id，但课件中找不到题干', ok: false);
      return;
    }
    if (state.closed && fromTimeline) return;
    if (!fromTimeline) state.closed = false;
    if (data['limit'] is num && integer(data['dt']) > 0) {
      _launch(state, data);
    }
    if (fromTimeline || data['limit'] is! num) {
      // Timeline entries can be stale; ask the server for authoritative timing.
      state.status = '正在确认作答时间';
      room.connection?.requestProblemInfo(id);
      return;
    }
    if (!fromTimeline)
      log('${room.lesson.title}：老师发布了${state.question.typeLabel}');
    _evaluate(room, state);
  }

  void _launch(QuestionState state, Json timing) {
    final old = state.question;
    final dt = integer(timing['dt'], old.dt);
    if (old.dt > 0 && dt != old.dt) {
      // A re-published problem is a new round; discard prepared answers.
      state.version++;
      state.submitTimer?.cancel();
      if (!state.submitted) {
        state.answer = null;
        state.answerText = null;
      }
    }
    state.question = old.launched(
      dt,
      integer(timing['limit']),
      serverOffsetMillis: timing['now'] == null
          ? null
          : integer(timing['now']) - DateTime.now().millisecondsSinceEpoch,
    );
  }

  void _applyTiming(LiveRoom room, String id, Json timing) {
    final state = room.questions[id];
    if (state == null || timing['limit'] is! num) return;
    if (timing['dt'] == null && state.question.dt <= 0) return;
    _launch(state, timing);
    _evaluate(room, state);
  }

  int _now(Question q) =>
      DateTime.now().millisecondsSinceEpoch + q.serverOffsetMillis;

  bool _open(Question q) =>
      q.dt > 0 &&
      _now(q) >= q.dt &&
      (q.limit == -1 || q.limit > 0 && _now(q) < q.dt + q.limit * 1000);

  int? _remainingMillis(Question q) =>
      q.limit > 0 ? q.dt + q.limit * 1000 - _now(q) : null;

  void _finish(LiveRoom room, String id, String status) {
    final state = room.questions[id];
    if (state == null) return;
    state.closed = true;
    state.submitTimer?.cancel();
    state.closeTimer?.cancel();
    state.status = state.submitted ? '已作答' : status;
  }

  void _evaluate(LiveRoom room, QuestionState state) {
    final q = state.question;
    if (state.submitted) {
      state.status = '已作答';
      return;
    }
    if (!_open(q)) {
      if (q.dt > 0 && q.limit >= 0) _finish(room, q.id, '作答已结束');
      return;
    }
    state.closed = false;
    final remaining = _remainingMillis(q);
    state.closeTimer?.cancel();
    if (remaining != null) {
      state.closeTimer = Timer(
        Duration(milliseconds: remaining),
        () => _finish(room, q.id, '作答已结束'),
      );
    }
    if (!settings.autoAnswer) {
      state.submitTimer?.cancel();
      state.status = '作答中（未开启自动答题）';
      return;
    }
    if (!settings.autoSubmit) state.submitTimer?.cancel();
    // Keep an armed countdown; re-sampling on every settings save would keep
    // pushing the submission back.
    if (state.submitTimer?.isActive == true) return;
    unawaited(_prepareAndSchedule(room, state));
  }

  /// Applies new settings to problems that are already open.
  void _reevaluateOpenQuestions() {
    for (final room in rooms.values) {
      if (room.ended) continue;
      for (final state in room.questions.values) {
        if (state.closed || state.submitted || state.question.dt <= 0) continue;
        _evaluate(room, state);
      }
    }
  }

  Future<void> _prepareAndSchedule(LiveRoom room, QuestionState state) async {
    if (state.preparing || state.submitting || state.submitted) return;
    final version = state.version;
    if (state.answer == null) {
      state.preparing = true;
      state.status = settings.answerMode == AnswerMode.ai
          ? '正在请求 AI'
          : '正在生成固定答案';
      try {
        final raw = await _generate(room, state);
        if (version != state.version || state.closed) return;
        state.answer = AiAnswerService.parse(raw, state.question);
        state.answerText = _render(state.answer);
      } catch (e) {
        if (version != state.version) return;
        state.status = '生成答案失败：$e';
        log('${room.lesson.title}：生成答案失败：$e', ok: false);
        return;
      } finally {
        state.preparing = false;
      }
    }
    if (!settings.autoSubmit) {
      state.status = '答案已准备，等待手动提交';
      return;
    }
    var delay = sampleSubmitDelayMillis();
    final remaining = _remainingMillis(state.question);
    if (remaining != null) {
      // Leave a safety margin so a slow network never misses the deadline.
      delay = min(delay, max(0, remaining - 5000));
    }
    state.status = '将在 ${(delay / 1000).ceil()} 秒后自动提交';
    state.submitTimer?.cancel();
    state.submitTimer = Timer(Duration(milliseconds: delay), () {
      if (version == state.version) {
        unawaited(submit(room, state).catchError((Object _) {}));
      }
    });
  }

  Future<String> _generate(LiveRoom room, QuestionState state) async {
    final question = state.question;
    if (settings.answerMode == AnswerMode.fixed) {
      final fixed = settings.fixedAnswerFor(question);
      if (fixed == null || fixed.trim().isEmpty) {
        throw const ApiFailure('此题型没有配置固定答案');
      }
      return fixed;
    }
    final slides = AiAnswerService.selectedSlides(
      room.presentations[state.presentationId],
      state.slideIndex,
      settings.slideScope,
    );
    Object? last;
    for (var attempt = 0; attempt <= settings.aiMaxRetries; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(
          Duration(seconds: max(2, settings.aiRequestIntervalSeconds)),
        );
      }
      try {
        return await ai.generate(
          settings: settings,
          question: question,
          slides: slides,
          loadImage: (url) async {
            final response = await _images.get<List<int>>(url);
            return Uint8List.fromList(response.data ?? const []);
          },
        );
      } catch (e) {
        last = e;
      }
    }
    throw last ?? const ApiFailure('AI 请求失败');
  }

  Future<void> submit(LiveRoom room, QuestionState state) async {
    if (state.submitted) throw const ApiFailure('该题已作答');
    if (state.answer == null) throw const ApiFailure('尚未准备答案');
    if (!_open(state.question) || state.closed || room.ended) {
      state.status = '作答已结束，未提交';
      throw const ApiFailure('作答时间已结束');
    }
    if (state.submitting) return;
    state.submitting = true;
    state.status = '正在提交';
    try {
      await api.submit(room.session, state.question, state.answer);
      state.submitted = true;
      state.answeredAt = DateTime.now();
      state.status = '已作答';
      log(
        '${room.lesson.title}：已提交${state.question.typeLabel}答案 ${state.answerText}',
      );
    } catch (e) {
      state.status = '提交失败：$e';
      log('${room.lesson.title}：提交失败：$e', ok: false);
      rethrow;
    } finally {
      state.submitting = false;
    }
  }

  Future<void> submitManually(String lessonId, String problemId) async {
    final room = rooms[lessonId];
    final state = room?.questions[problemId];
    if (room == null || state == null) throw const ApiFailure('题目不存在');
    state.submitTimer?.cancel();
    await submit(room, state);
  }

  Future<void> setAnswer(String lessonId, String problemId, String raw) async {
    final room = rooms[lessonId];
    final state = room?.questions[problemId];
    if (room == null || state == null) throw const ApiFailure('题目不存在');
    if (state.submitted) throw const ApiFailure('该题已作答');
    state.answer = AiAnswerService.parse(raw, state.question);
    state.answerText = _render(state.answer);
    state.submitTimer?.cancel();
    state.status = '答案已修改，等待手动提交';
  }

  Future<void> locationCheckin(LiveRoom room) async {
    try {
      final status = await api.locationStatus(room.session);
      if (status.signed) {
        room.location = '已完成位置签到';
        return;
      }
      if (!status.available) {
        room.location = '当前没有可用的位置签到';
        return;
      }
      final ok = await api.locationSubmit(room.session, status);
      room.location = ok ? '已完成位置签到（${status.address}）' : '位置签到未确认';
      log('${room.lesson.title}：${room.location}', ok: ok);
      unawaited(_syncAttendance(room));
    } catch (e) {
      room.location = '位置签到失败：$e';
      log('${room.lesson.title}：位置签到失败：$e', ok: false);
    }
  }

  /// One draw from N(mean, sigma²) seconds, truncated at zero.
  int sampleSubmitDelayMillis() {
    // Box–Muller; 1 - u keeps the logarithm finite.
    final u1 = 1 - random.nextDouble(), u2 = random.nextDouble();
    final z = sqrt(-2 * math.log(u1)) * cos(2 * pi * u2);
    final seconds = submitDelayMean + submitDelaySigma * z;
    return max(0, (seconds * 1000).round());
  }

  Future<void> updateSettings(Json patch) async {
    double? number(String key) {
      final value = patch[key];
      final n = value is num ? value.toDouble() : double.tryParse(str(value));
      return n != null && n.isFinite ? n : null;
    }

    final mean = number('submitDelayMean'), sigma = number('submitDelaySigma');
    if (mean != null || sigma != null) {
      submitDelayMean = (mean ?? submitDelayMean).clamp(0, 600).toDouble();
      submitDelaySigma = (sigma ?? submitDelaySigma).clamp(0, 120).toDouble();
      await store.setSubmitDelay(submitDelayMean, submitDelaySigma);
    }
    final current = settings.toJson();
    for (final entry in patch.entries) {
      if (!current.containsKey(entry.key)) continue;
      if (entry.key == 'apiKey' && str(entry.value).startsWith('••')) continue;
      current[entry.key] = entry.value;
    }
    final next = AppSettings.fromJson(current);
    next.autoSubmitDelaySeconds = next.autoSubmitDelaySeconds.clamp(0, 600);
    next.aiMaxRetries = next.aiMaxRetries.clamp(0, 10);
    next.aiRequestIntervalSeconds = next.aiRequestIntervalSeconds.clamp(0, 120);
    settings = next;
    await store.setSettings(next);
    log('设置已保存');
    _reevaluateOpenQuestions();
    if (settings.autoEnter) unawaited(refresh());
  }

  /// Lists models for the values currently typed in the panel; a blank or
  /// masked key falls back to the saved one so it never has to be retyped.
  Future<List<String>> aiModels({String? baseUrl, String? apiKey}) {
    final url = (baseUrl ?? '').trim().isEmpty ? settings.baseUrl : baseUrl!;
    final key = (apiKey ?? '').trim().isEmpty || apiKey!.startsWith('••')
        ? settings.apiKey
        : apiKey.trim();
    if (url.trim().isEmpty) throw const ApiFailure('请先填写 AI base_url');
    if (key.isEmpty) throw const ApiFailure('请先填写 AI api_key');
    return ai.models(baseUrl: url.trim(), apiKey: key);
  }

  // ---------------------------------------------------------------- views

  static String _render(dynamic answer) {
    if (answer is List)
      return answer
          .map(str)
          .join(
            answer.length > 1 && answer.every((e) => str(e).length == 1)
                ? ''
                : '；',
          );
    if (answer is Map) return str(answer['content']);
    return str(answer);
  }

  Json settingsView() {
    final json = settings.toJson();
    final key = settings.apiKey;
    json['apiKey'] = key.isEmpty
        ? ''
        : '••••${key.substring(max(0, key.length - 4))}';
    json['submitDelayMean'] = submitDelayMean;
    json['submitDelaySigma'] = submitDelaySigma;
    for (final k in const [
      'autoSubmitDelaySeconds',
      'autoStartService',
      'appAutoStart',
      'serviceTimeoutMinutes',
      'backgroundMode',
      'iosBackgroundConsentMode',
    ]) {
      json.remove(k);
    }
    return json;
  }

  Json snapshot() => {
    'server': server.name,
    'servers': [
      for (final s in RainServer.values) {'name': s.name, 'label': s.label},
    ],
    'account': account?.toJson(),
    'error': error,
    'lastRefresh': lastRefresh?.toIso8601String(),
    'qr': qrStatus == null
        ? null
        : {
            'status': qrStatus,
            'svg': qrSvg,
            'image': qrImage,
            'expiresAt': qrExpiresAt?.toIso8601String(),
          },
    'liveLessons': [
      for (final l in liveLessons)
        {
          'id': l.id,
          'title': l.title,
          'startedAt': l.startedAt,
          'entered': rooms.containsKey(l.id) && !rooms[l.id]!.ended,
        },
    ],
    'rooms': [
      for (final room in rooms.values)
        {
          'lessonId': room.lesson.id,
          'title': room.lesson.title,
          'status': room.status,
          'ended': room.ended,
          'attendance': room.attendance,
          'attendanceSource': room.attendanceSource,
          'attendanceCheckedAt': room.attendanceCheckedAt?.toIso8601String(),
          'location': room.location,
          'deck': _deckView(room),
          'questions': [
            for (final q in room.questions.values.where(
              (q) => q.question.dt > 0 || q.submitted,
            ))
              {
                'id': q.question.id,
                'type': q.question.typeLabel,
                'body': AiAnswerService.plainText(q.question.body),
                'options': q.question.options.map(
                  (k, v) => MapEntry(k, AiAnswerService.plainText(v)),
                ),
                'status': q.status,
                'answer': q.answerText,
                'submitted': q.submitted,
                'open': !q.closed && _open(q.question),
                'publishedAt': q.question.dt > 0
                    ? q.question.dt - q.question.serverOffsetMillis
                    : null,
                'answeredAt': q.answeredAt?.millisecondsSinceEpoch,
                'deadline': q.question.limit > 0
                    ? q.question.dt +
                          q.question.limit * 1000 -
                          q.question.serverOffsetMillis
                    : null,
              },
          ],
        },
    ],
    'settings': settingsView(),
    'logs': [for (final e in logs.reversed.take(150)) e.toJson()],
  };

  Json? _deckView(LiveRoom room) {
    final deck = room.presentations[room.currentPresentationId];
    if (deck == null || room.ended) return null;
    return {
      'id': deck.id,
      'title': deck.title,
      'current': room.currentSlide.clamp(0, max(0, deck.slides.length - 1)),
      'changedAt': room.slideChangedAt?.toIso8601String(),
      'slides': [
        for (final s in deck.slides)
          {'url': s.imageUrl, 'question': s.question?.typeLabel},
      ],
    };
  }

  // ---------------------------------------------------------------- library

  Library? library;
  Timer? _libraryTimer;

  /// Archive per server+account so switching accounts never mixes data.
  Future<void> openLibrary() async {
    final user = account;
    if (user == null) return;
    final dir = '${store.file.parent.path}/ppt/${server.name}_${user.id}';
    if (library?.root.path == dir) return;
    final next = Library(dir, api: () => api, log: log);
    await next.load();
    library = next;
    _libraryTimer?.cancel();
    if (startPoller) {
      void run() => unawaited(syncLibrary().catchError((Object _) {}));
      Timer(const Duration(seconds: 20), run);
      _libraryTimer = Timer.periodic(const Duration(hours: 6), (_) => run());
    }
  }

  /// Live lessons are skipped: their summaries only exist after class.
  Future<void> syncLibrary({Set<String>? onlyLessons}) async {
    final lib = library;
    if (lib == null || account == null) throw const ApiFailure('请先登录雨课堂');
    await lib.sync(
      onlyLessons: onlyLessons,
      skip: {
        for (final room in rooms.values)
          if (!room.ended) room.lesson.id,
      },
    );
  }

  Future<void> dispose() async {
    _poller?.cancel();
    _libraryTimer?.cancel();
    for (final room in rooms.values) {
      _closeRoom(room);
    }
  }

  String encode() => jsonEncode(snapshot());
}
