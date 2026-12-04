import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'core/data/rain_api.dart';
import 'core/domain/models.dart';

/// Local archive of every presentation the account can see after class:
/// slide images (their CDN links expire after about an hour) plus problem
/// text, options, correct answers and the account's own answers.
///
/// Layout under [root]:
///   index.json               courses, lessons and deck summaries
///   decks/<id>.json          one presentation
///   decks/<id>/<n>.<ext>     slide images
class Library {
  final Directory root;
  final RainApi Function() api;
  final void Function(String text, {bool ok}) log;

  /// Test seams.
  final Future<Json> Function(String lessonId, String presentationId)?
  summaryLoader;
  final Future<Uint8List> Function(String url)? imageLoader;
  final Duration pause;

  Json _index = {'courses': {}, 'lessons': {}, 'decks': {}};
  bool running = false;
  String progress = '';
  DateTime? lastSync;
  int lastErrors = 0;
  Future<void>? _current;

  Library(
    String directory, {
    required this.api,
    required this.log,
    this.summaryLoader,
    this.imageLoader,
    this.pause = const Duration(milliseconds: 150),
  }) : root = Directory(directory);

  final _cdn = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
      responseType: ResponseType.bytes,
      followRedirects: true,
    ),
  );

  File get _indexFile => File('${root.path}/index.json');
  Directory _deckDir(String id) => Directory('${root.path}/decks/$id');
  File _deckFile(String id) => File('${root.path}/decks/$id.json');

  static final _id = RegExp(r'^[0-9A-Za-z_-]{1,40}$');
  static final _imageName = RegExp(r'^\d{1,4}\.(jpg|jpeg|png|webp)$');

  Future<void> load() async {
    await root.create(recursive: true);
    if (await _indexFile.exists()) {
      try {
        _index = object(jsonDecode(await _indexFile.readAsString()));
      } on FormatException {
        log('课件索引损坏，将重新同步', ok: false);
      }
    }
    lastSync = DateTime.tryParse(str(_index['lastSync']));
  }

  Future<void> _write(File file, Object value) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(value), flush: true);
    await temp.rename(file.path);
  }

  Json get _courses => object(_index['courses']);
  Json get _lessons => object(_index['lessons']);
  Json get _decks => object(_index['decks']);

  // ------------------------------------------------------------------ views

  Json indexView() {
    final lessons = _lessons, decks = _decks;
    final byCourse = <String, List<Json>>{};
    for (final entry in lessons.entries) {
      final lesson = object(entry.value);
      byCourse.putIfAbsent(str(lesson['course']), () => []).add({
        'id': entry.key,
        'title': lesson['title'],
        'startedAt': lesson['startedAt'],
        'decks': [
          for (final id in array(lesson['decks']))
            if (decks[str(id)] != null) {'id': str(id), ...object(decks[str(id)])},
        ],
      });
    }
    return {
      'status': {
        'running': running,
        'progress': progress,
        'lastSync': lastSync?.toIso8601String(),
        'errors': lastErrors,
      },
      'courses': [
        for (final entry in _courses.entries)
          {
            'id': entry.key,
            ...object(entry.value),
            'lessons': (byCourse[entry.key] ?? [])
              ..sort(
                (a, b) => integer(b['startedAt']).compareTo(
                  integer(a['startedAt']),
                ),
              ),
          },
      ],
    };
  }

  Future<Json?> deck(String id) async {
    if (!_id.hasMatch(id)) return null;
    final file = _deckFile(id);
    if (!await file.exists()) return null;
    return object(jsonDecode(await file.readAsString()));
  }

  /// Returns the image path only for safe names inside the deck folder.
  File? image(String deckId, String name) {
    if (!_id.hasMatch(deckId) || !_imageName.hasMatch(name)) return null;
    return File('${_deckDir(deckId).path}/$name');
  }

  // ------------------------------------------------------------------ sync

  /// Runs at most one sync at a time; concurrent callers share it.
  Future<void> sync({Set<String>? onlyLessons, Set<String> skip = const {}}) {
    return _current ??= _sync(onlyLessons, skip).whenComplete(() {
      _current = null;
    });
  }

  Future<void> _sync(Set<String>? onlyLessons, Set<String> skip) async {
    running = true;
    var errors = 0, newDecks = 0;
    final rain = api();
    try {
      progress = '正在读取课程列表';
      final courses = await rain.courses();
      final courseIndex = _courses;
      for (final course in courses) {
        courseIndex[course.classroomId] = {
          'name': course.name,
          'classroom': course.classroomName,
          'teacher': course.teacher,
          'archived': course.archived,
        };
      }
      _index['courses'] = courseIndex;
      for (final course in courses) {
        final lessons = <Lesson>[];
        for (var page = 0; page < 50; page++) {
          progress = '正在读取「${course.name}」的课堂列表';
          final result = await rain.lessons(course, page);
          lessons.addAll(result.lessons);
          await Future<void>.delayed(pause);
          if (!result.hasMore) break;
        }
        for (final lesson in lessons) {
          if (onlyLessons != null && !onlyLessons.contains(lesson.id)) continue;
          if (skip.contains(lesson.id) || lesson.oldVersion) continue;
          if (_upToDate(lesson)) continue;
          try {
            newDecks += await _syncLesson(rain, course, lesson);
          } catch (e) {
            errors++;
            log('课件同步失败：${course.name} · ${lesson.title}：$e', ok: false);
          }
          await _write(_indexFile, _index);
        }
      }
      lastSync = DateTime.now();
      _index['lastSync'] = lastSync!.toIso8601String();
      await _write(_indexFile, _index);
      progress = errors == 0 ? '同步完成' : '同步完成，$errors 节课失败，下次重试';
      if (newDecks > 0 || errors > 0) {
        log('课件同步完成：新增或更新 $newDecks 份课件，失败 $errors 节', ok: errors == 0);
      }
    } catch (e) {
      errors++;
      progress = '同步失败：$e';
      log('课件同步失败：$e', ok: false);
    } finally {
      lastErrors = errors;
      running = false;
    }
  }

  /// Completed lessons older than two days are final (grades included).
  bool _upToDate(Lesson lesson) {
    final cached = object(_lessons[lesson.id]);
    if (cached.isEmpty || cached['complete'] != true) return false;
    final started = integer(cached['startedAt'], lesson.startedAt);
    final age = DateTime.now().millisecondsSinceEpoch - started;
    return started > 0 && age > const Duration(days: 2).inMilliseconds;
  }

  Future<int> _syncLesson(RainApi rain, Course course, Lesson lesson) async {
    progress = '正在同步「${course.name}」· ${lesson.title}';
    final detail = await rain.detail(lesson);
    await Future<void>.delayed(pause);
    var complete = true;
    final ids = <String>[];
    for (final ref in detail.presentations) {
      if (!_id.hasMatch(ref.id)) continue;
      ids.add(ref.id);
      final ok = await _syncDeck(rain, course, lesson, ref);
      complete &= ok;
    }
    final lessons = _lessons;
    lessons[lesson.id] = {
      'course': course.classroomId,
      'title': lesson.title,
      'startedAt': lesson.startedAt,
      'decks': ids,
      'complete': complete,
    };
    _index['lessons'] = lessons;
    return ids.length;
  }

  Future<Json> _summary(RainApi rain, String lessonId, String id) async {
    if (summaryLoader != null) return summaryLoader!(lessonId, id);
    final response = await rain.dio.get<dynamic>(
      '/api/v3/lesson-summary/student/presentation',
      queryParameters: {'lesson_id': lessonId, 'presentation_id': id},
    );
    var body = response.data;
    if (body is String) body = jsonDecode(body);
    final json = object(body);
    final code = integer(json['code'] ?? json['errcode']);
    if (code != 0 || json['data'] is! Map) {
      throw ApiFailure(firstText([json['msg'], '课件摘要不可用（$code）']), code);
    }
    return object(json['data']);
  }

  /// HTML → text: inline tags (sub/sup/span) vanish without adding spaces,
  /// block boundaries become newlines; output is rendered with textContent.
  static String _text(dynamic value) => str(value)
      .replaceAll(
        RegExp(r'<br\s*/?>|</p>|</div>|</li>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r' *\n\s*'), '\n')
      .trim();

  static String _answerText(dynamic answer) {
    if (answer is List) return answer.map(str).join(answer.every((e) => str(e).length == 1) ? '' : '；');
    if (answer is Map) return _text(answer['content']);
    return _text(answer);
  }

  Future<bool> _syncDeck(
    RainApi rain,
    Course course,
    Lesson lesson,
    PresentationRef ref,
  ) async {
    final data = await _summary(rain, lesson.id, ref.id);
    await Future<void>.delayed(pause);
    final slides = array(data['slides']).map(object).toList();
    final previous = await deck(ref.id);
    final known = {
      for (final s in array(previous?['slides']).map(object))
        integer(s['index']): str(s['image']),
    };
    final dir = _deckDir(ref.id);
    await dir.create(recursive: true);
    var complete = true;
    final out = <Json>[];
    var questions = 0;
    for (var i = 0; i < slides.length; i++) {
      final s = slides[i];
      final index = integer(s['index'], i + 1);
      var image = known[index] ?? '';
      if (image.isEmpty || !await File('${dir.path}/$image').exists()) {
        image = '';
        final url = str(s['cover']);
        if (url.startsWith('https://')) {
          try {
            final bytes = await _download(url);
            final ext = _extension(bytes);
            image = '$index.$ext';
            await File('${dir.path}/$image').writeAsBytes(bytes, flush: true);
          } catch (e) {
            complete = false;
          }
          await Future<void>.delayed(pause);
        } else {
          complete = false;
        }
      }
      Json? question;
      final problem = object(s['problem']);
      if (problem.isNotEmpty) {
        questions++;
        final content = object(problem['content']);
        final result = object(s['result']);
        final type = integer(content['problemType'] ?? problem['problemType']);
        final options = [
          for (final o in array(content['options']).map(object))
            {'key': str(o['key']), 'value': _text(o['value'])},
        ];
        final correct = result['correctAnswer'] ?? content['answer'];
        final maxScore = integer(content['score'] ?? problem['score']);
        final score = result['score'];
        question = {
          'id': str(problem['problemId']),
          'type': Question(
            id: '',
            body: '',
            type: type,
            options: {for (final o in options) str(o['key']): str(o['value'])},
          ).typeLabel,
          'body': _text(content['body']),
          'options': options,
          'correct': correct == null ? null : _answerText(correct),
          'mine': result['answer'] == null ? null : _answerText(result['answer']),
          'isCorrect': result['correct'] is bool ? result['correct'] : null,
          'score': score is num && maxScore > 0 ? score / maxScore * 100 : null,
          'sendTime': integer(problem['sendTime']) == 0 ? null : integer(problem['sendTime']),
          'submitTime': integer(result['submitTime']) == 0 ? null : integer(result['submitTime']),
        };
      }
      out.add({'index': index, 'image': image, 'question': question});
    }
    final title = firstText([object(data['presentation'])['title'], ref.title]);
    await _write(_deckFile(ref.id), {
      'id': ref.id,
      'title': title,
      'lessonId': lesson.id,
      'lessonTitle': lesson.title,
      'course': course.name,
      'startedAt': lesson.startedAt,
      'slides': out,
    });
    final decks = _decks;
    decks[ref.id] = {
      'title': title,
      'slides': out.length,
      'questions': questions,
      'complete': complete,
      'syncedAt': DateTime.now().toIso8601String(),
    };
    _index['decks'] = decks;
    return complete;
  }

  Future<Uint8List> _download(String url) async {
    if (imageLoader != null) return imageLoader!(url);
    final response = await _cdn.get<List<int>>(url);
    final bytes = Uint8List.fromList(response.data ?? const []);
    if (bytes.isEmpty) throw const ApiFailure('图片为空');
    return bytes;
  }

  static String _extension(Uint8List b) {
    if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50) return 'png';
    if (b.length > 2 && b[0] == 0xff && b[1] == 0xd8) return 'jpg';
    if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45) return 'webp';
    throw const ApiFailure('不支持的图片格式');
  }

  static String contentType(String name) => switch (name.split('.').last) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };
}
