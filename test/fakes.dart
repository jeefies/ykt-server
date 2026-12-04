import 'dart:async';
import 'dart:io';

import 'package:ykt_server/core/data/live_connection.dart';
import 'package:ykt_server/core/data/rain_api.dart';
import 'package:ykt_server/core/domain/models.dart';
import 'package:ykt_server/engine.dart';
import 'package:ykt_server/store.dart';

const single = Question(
  id: 'p1',
  body: '1+1=?',
  type: 1,
  options: {'A': '2', 'B': '3', 'C': '4', 'D': '5'},
);
const multiple = Question(
  id: 'p2',
  body: '哪些是偶数',
  type: 2,
  options: {'A': '2', 'B': '4', 'C': '5', 'D': '7'},
  selectionLimit: 4,
);
const lesson = Lesson(
  id: 'L1',
  courseId: 'C1',
  classroomId: 'R1',
  title: '高等数学',
  live: true,
);

/// Records every call the engine makes; never touches the network.
class FakeApi extends RainApi {
  FakeApi(RainServer server) : super(server: server);

  final submitted = <String, dynamic>{};
  final calls = <String>[];
  List<Lesson> live = [lesson];
  Object? liveError;
  Map<String, Presentation> decks = {
    'deck1': const Presentation(
      id: 'deck1',
      title: '第一章',
      slides: [
        Slide(id: 's1', index: 1, imageUrl: ''),
        Slide(id: 's2', index: 2, imageUrl: '', question: single),
        Slide(id: 's3', index: 3, imageUrl: '', question: multiple),
      ],
      answersKnown: true,
    ),
  };
  LocationCheckin location = const LocationCheckin(
    signed: false,
    available: true,
    latitude: 30.5,
    longitude: 114.3,
    address: '教学楼',
    roundId: '1:a',
  );
  Completer<void>? pollGate;

  final courseList = [
    const Course(courseId: 'C1', classroomId: 'R1', name: '组合数学', classroomName: '1班', teacher: '王老师'),
  ];
  final history = <Lesson>[
    Lesson(id: 'H1', courseId: 'C1', classroomId: 'R1', title: '第一次课', startedAt: DateTime.now().subtract(const Duration(days: 10)).millisecondsSinceEpoch),
    Lesson(id: 'H2', courseId: 'C1', classroomId: 'R1', title: '第二次课', startedAt: DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch),
  ];
  Map<String, List<PresentationRef>> lessonDecks = {
    'H1': [const PresentationRef('100', '第一章')],
    'H2': [const PresentationRef('200', '第二章')],
    'L1': [const PresentationRef('deck1', '直播课件')],
  };

  @override
  Future<List<Course>> courses() async {
    calls.add('courses');
    return courseList;
  }

  @override
  Future<LessonPage> lessons(Course course, int page) async {
    calls.add('lessons:$page');
    return LessonPage(page == 0 ? [...history, lesson] : [], false);
  }

  @override
  Future<LessonDetail> detail(Lesson lesson) async {
    calls.add('detail:${lesson.id}');
    return LessonDetail(lesson: lesson, presentations: lessonDecks[lesson.id] ?? []);
  }

  @override
  Future<Account> profile() async {
    calls.add('profile');
    userId = 'u1';
    return const Account(id: 'u1', name: '测试用户', school: '测试大学');
  }

  @override
  Future<Json> createQr() async {
    calls.add('createQr');
    return {'token': 't', 'qrContent': 'https://example.com/qr', 'expireSeconds': 60};
  }

  @override
  Future<bool> pollQr(String token) async {
    calls.add('pollQr');
    await (pollGate ??= Completer<void>()).future;
    return true;
  }

  @override
  void cancelLogin() => calls.add('cancelLogin');

  @override
  Future<List<Lesson>> liveLessons() async {
    calls.add('liveLessons');
    if (liveError != null) throw liveError!;
    return live;
  }

  @override
  Future<ClassroomSession> checkin(String lessonId) async {
    calls.add('checkin:$lessonId');
    return ClassroomSession(
      userId: 'u1',
      lessonId: lessonId,
      bearer: 'b',
      lessonToken: 'tok',
      server: server,
    );
  }

  AttendanceStatus report = AttendanceStatus.signed;
  Object? reportError, locationError;

  @override
  Future<AttendanceStatus> attendance(Lesson lesson) async {
    if (reportError != null) throw reportError!;
    return report;
  }

  @override
  Future<Presentation> presentation(
    String lessonId,
    String presentationId, {
    ClassroomSession? session,
    bool withAnswers = true,
  }) async {
    calls.add('presentation:$presentationId');
    final deck = decks[presentationId];
    if (deck == null) throw const ApiFailure('课件不存在');
    return deck;
  }

  @override
  Future<void> submit(
    ClassroomSession session,
    Question question,
    dynamic answer,
  ) async {
    calls.add('submit:${question.id}');
    submitted[question.id] = answer;
  }

  @override
  Future<LocationCheckin> locationStatus(ClassroomSession session) async {
    if (locationError != null) throw locationError!;
    return location;
  }

  @override
  Future<bool> locationSubmit(
    ClassroomSession session,
    LocationCheckin confirmed, {
    bool Function()? shouldSubmit,
  }) async {
    calls.add('locationSubmit:${confirmed.latitude},${confirmed.longitude}');
    return true;
  }

  @override
  void locationRoundChanged(String lessonId) =>
      calls.add('locationRound:$lessonId');

  @override
  Future<void> logout() async {
    calls.add('logout');
    userId = null;
  }
}

class FakeConnection extends LiveConnection {
  final void Function(Json event) emit;
  final requestedProblems = <String>[];
  int timelineRequests = 0;
  bool connected = false, closed = false;

  FakeConnection(
    super.session,
    void Function(Json event) onEvent,
    void Function(String status) onStatus,
  ) : emit = onEvent,
      super(onEvent: onEvent, onStatus: onStatus);

  @override
  Future<void> connect() async => connected = true;

  @override
  Future<void> close() async => closed = true;

  @override
  bool requestProblemInfo(String id) {
    requestedProblems.add(id);
    return true;
  }

  @override
  bool requestTimeline() {
    timelineRequests++;
    return true;
  }
}

class Harness {
  final Store store;
  final Engine engine;
  final FakeApi api;
  final connections = <FakeConnection>[];
  Harness._(this.store, this.engine, this.api);

  static Future<Harness> create({
    bool loggedIn = true,
    String? directory,
  }) async {
    final dir = directory == null
        ? await Directory.systemTemp.createTemp('ykt_test_')
        : Directory(directory);
    await dir.create(recursive: true);
    final store = Store(dir.path);
    await store.load();
    late Harness harness;
    FakeApi? api;
    final engine = Engine(
      store,
      startPoller: false,
      apiFactory: (server, _) => api = FakeApi(server),
      connectionFactory: (session, onEvent, onStatus) {
        final c = FakeConnection(session, onEvent, onStatus);
        harness.connections.add(c);
        return c;
      },
    );
    await engine.start();
    harness = Harness._(store, engine, api!);
    if (loggedIn) {
      engine.account = await harness.api.profile();
      harness.api.calls.clear();
    }
    engine.settings
      ..autoEnter = false
      ..autoAnswer = true
      ..autoSubmit = true
      ..answerMode = AnswerMode.fixed;
    engine
      ..submitDelayMean = 0
      ..submitDelaySigma = 0;
    return harness;
  }

  FakeApi get currentApi => engine.api as FakeApi;

  Future<LiveRoom> enter() async {
    await engine.refresh();
    await engine.enter(lesson.id);
    return engine.rooms[lesson.id]!;
  }
}

int nowMs() => DateTime.now().millisecondsSinceEpoch;

Json unlock(String id, {int? dt, int limit = 60, String pres = 'deck1'}) => {
  'op': 'unlockproblem',
  'problem': {
    'prob': id,
    'pres': pres,
    'dt': dt ?? nowMs(),
    'limit': limit,
    'now': nowMs(),
  },
};

/// Waits until [condition] holds, failing after [timeout].
Future<void> until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('条件未满足');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
