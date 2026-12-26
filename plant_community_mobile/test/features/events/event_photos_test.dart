import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/services/event_photos.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/services/forum_photo_downscale.dart';
import 'package:plant_community_mobile/services/api_service.dart';

import '../forum/support/forum_test_support.dart';
import 'support/event_builders.dart';
import 'support/fake_events_api.dart';

class _Viewer extends Notifier<String?> {
  @override
  String? build() => 'amy';

  void set(String? viewer) => state = viewer;
}

final _viewer = NotifierProvider<_Viewer, String?>(_Viewer.new);

const _offline = EventFailure(FailureKind.offline, 'Check your connection.');
const _gone = EventFailure(FailureKind.gone, 'Gone.', status: 404);

/// The file's first bytes are all that is looked at before it is sent.
const _jpeg = [0xFF, 0xD8, 0xFF, 1, 2, 3];
final _gif = ascii.encode('GIF89a...');

EventDetail _withCover(String? url) => anEvent().copyWith(coverUrl: url);

/// An app with [api] behind it and `amy` signed in. Nothing listens to its
/// photos, as while no page of the event is open.
class _App {
  _App() {
    api.coverResult = _withCover('new.jpg');
    addTearDown(container.dispose);
    addTearDown(() => _folder.deleteSync(recursive: true));
  }

  final _folder = Directory.systemTemp.createTempSync('picked');
  final api = FakeEventsApi();
  late final container = ProviderContainer(
    overrides: [
      eventsApiProvider.overrideWithValue(api),
      forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
    ],
  );

  EventPhotos get photos => container.read(eventPhotosProvider.notifier);
  EventPhoto? get shown => container.read(eventPhotosProvider)['swap'];
  void signIn(String? viewer) => container.read(_viewer.notifier).set(viewer);

  File file(String name, List<int> bytes) =>
      File('${_folder.path}/$name')..writeAsBytesSync(bytes);

  /// A photo as the form has it: picked, and in the app's own folder.
  Future<PhotoChange> pick([List<int> bytes = _jpeg]) async =>
      (await pickEventPhoto(
        FakeForumImagePicker(nextPath: file('mine.jpg', bytes).path),
      ))!;

  /// The photos sent, and 'removeCover' for each taken off.
  List<Object?> get sent => [
    for (final call in api.calls)
      if (call.method == 'setCover')
        call.args.last
      else if (call.method == 'removeCover')
        call.method,
  ];
}

bool _isKept(PhotoChange photo) => File(photo.path!).existsSync();

class _Server implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final List<String> bodies = [];
  int status = 200;
  Object body = <String, Object?>{'slug': 'swap', 'cover_url': 'new.jpg'};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final bytes = <int>[];
    if (requestStream != null) await requestStream.forEach(bytes.addAll);
    bodies.add(latin1.decode(bytes));
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the request', () {
    late _Server server;
    late ApiService service;
    late DebugPrintCallback print;

    setUp(() {
      print = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {};
      server = _Server();
      service = ApiService(baseUrl: 'http://api.test/api/v1', authToken: 'jwt');
      service.dioForTesting.httpClientAdapter = server;
    });
    tearDown(() => debugPrint = print);

    test('the_photo_is_put_not_posted', () async {
      final photo = await _App().pick();
      addTearDown(() => discardEventPhoto(photo));
      final saved = await HttpEventsApi(service).setCover('swap', photo.path!);

      final request = server.requests.single;
      expect(request.method, 'PUT');
      expect('${request.uri}', 'http://api.test/api/v1/events/swap/cover/');
      // Ten megabytes on a slow connection.
      expect(request.receiveTimeout, const Duration(seconds: 180));
      expect(request.sendTimeout, const Duration(seconds: 180));
      expect(
        server.bodies.single.toLowerCase(),
        allOf(
          contains('name="image"; filename="photo.jpg"'),
          contains('content-type: image/jpeg'),
        ),
      );
      expect(saved.coverUrl, 'new.jpg');
    });

    test('taking the photo off deletes it', () async {
      server.body = {'slug': 'swap', 'cover_url': null};
      final saved = await HttpEventsApi(service).removeCover('swap');
      expect(server.requests.single.method, 'DELETE');
      expect(server.requests.single.uri.path, '/api/v1/events/swap/cover/');
      expect(saved.coverUrl, isNull);
    });

    test('a refused photo has the server’s code', () async {
      server
        ..status = 400
        ..body = {'message': 'Check this value.', 'code': 'invalid'};
      final photo = await _App().pick();
      addTearDown(() => discardEventPhoto(photo));
      await expectLater(
        HttpEventsApi(service).setCover('swap', photo.path!),
        throwsA(isA<EventFailure>().having((e) => e.code, 'code', 'invalid')),
      );
    });

    test('post_uploads_are_unchanged', () async {
      final photo = _App().file('leaf.png', [1, 2, 3]);
      await service.uploadFile(
        '/diagnosis/',
        filePath: photo.path,
        data: {'symptoms': 'brown spots'},
      );
      final request = server.requests.single;
      expect(request.method, 'POST');
      expect(request.contentType, startsWith('multipart/form-data; boundary='));
      expect(request.sendTimeout, const Duration(seconds: 30));
      expect(request.receiveTimeout, const Duration(seconds: 30));
      expect(
        server.bodies.single,
        allOf(
          contains('name="image"; filename="leaf.png"'),
          contains('brown spots'),
        ),
      );
    });
  });

  group('picking', () {
    test('the photo is copied, under a name of its own', () async {
      final app = _App();
      final file = app.file('Me at home.JPG', _jpeg);
      final photo = (await pickEventPhoto(
        FakeForumImagePicker(nextPath: file.path),
      ))!;
      expect(photo.path, endsWith('/photo.jpg'));
      file.deleteSync();
      expect(File(photo.path!).readAsBytesSync(), _jpeg);

      discardEventPhoto(photo);
      expect(File(photo.path!).parent.existsSync(), isFalse);
      discardEventPhoto(photo);
    });

    test('its kind is read from the file, not its name', () async {
      final photo = await _App().pick(_gif);
      addTearDown(() => discardEventPhoto(photo));
      expect(photo.path, endsWith('/photo.gif'));
    });

    test('a kind the server does not take is refused, and not kept', () async {
      final before = _copies();
      await expectLater(
        _App().pick(ascii.encode('....ftypheic')),
        throwsA(
          isA<PhotoProblem>().having(
            (e) => e.message,
            'message',
            'That file can’t be used. Pick a JPEG, PNG, GIF or WebP.',
          ),
        ),
      );
      expect(_copies(), before);
    });

    test('the forum’s smaller copy is not left behind', () async {
      final big = img.encodeJpg(img.Image(width: 40, height: 20));
      final small = await downscaleForumPhoto(
        _App().file('big.jpg', big).path,
        maxEdgePx: 10,
        maxBytes: 100000,
      );
      final photo = (await pickEventPhoto(
        FakeForumImagePicker(nextPath: small),
      ))!;
      addTearDown(() => discardEventPhoto(photo));
      expect(_isKept(photo), isTrue);
      expect(File(small).existsSync(), isFalse);
    });

    test('a smaller copy that cannot be written leaves nothing', () async {
      final temp = Directory.systemTemp.createTempSync('temp');
      addTearDown(() => temp.deleteSync(recursive: true));
      // One letter more than a file's name can have, once it ends in ".jpg".
      final big = _App().file(
        'x' * 252,
        img.encodeJpg(img.Image(width: 40, height: 20)),
      );
      await IOOverrides.runZoned(
        () => expectLater(
          downscaleForumPhoto(big.path, maxEdgePx: 10, maxBytes: 100000),
          throwsA(isA<FileSystemException>()),
        ),
        getSystemTempDirectory: () => temp,
      );
      expect(temp.listSync(), isEmpty);
    });

    test('a cancelled pick is nothing, and a failed one says why', () async {
      expect(await pickEventPhoto(FakeForumImagePicker()), isNull);

      Future<String> problem(Object thrown) async {
        try {
          await pickEventPhoto(FakeForumImagePicker(throwOnPick: thrown));
        } on PhotoProblem catch (e) {
          return e.message;
        }
        fail('no PhotoProblem');
      }

      expect(
        await problem(ApiException('That photo is over 10 MB.')),
        'That photo is over 10 MB.',
      );
      expect(
        await problem(Exception('denied')),
        'Couldn’t open that photo. Try again.',
      );
    });
  });

  test('a_failed_photo_can_be_sent_again', () async {
    final app = _App();
    final photo = await app.pick();
    app.api.failures['setCover'] = _offline;
    await app.photos.send('swap', photo);
    expect(app.shown?.change, photo);
    expect(app.shown?.error, _offline);
    expect(_isKept(photo), isTrue);

    app.api.failures.clear();
    final hold = app.api.hold('setCover');
    final sending = app.photos.send('swap', photo);
    expect(app.shown?.isSending, isTrue);
    hold.complete();
    await sending;
    expect(app.sent, [photo.path, photo.path]);
    expect(app.shown?.isSaved, isTrue);
    expect(_isKept(photo), isFalse);

    app.photos.shown('swap');
    expect(app.shown, isNull);
  });

  test('one that is not saved stays when it is said to be shown', () async {
    final app = _App();
    final photo = await app.pick();
    addTearDown(() => discardEventPhoto(photo));
    app.api.failures['setCover'] = _offline;
    await app.photos.send('swap', photo);
    app.photos.shown('swap');
    expect(app.shown?.error, _offline);
  });

  test('the same photo sent twice goes once', () async {
    final app = _App();
    final photo = await app.pick();
    await Future.wait([
      app.photos.send('swap', photo),
      app.photos.send('swap', photo),
    ]);
    expect(app.sent, [photo.path]);
    expect(app.shown?.isSaved, isTrue);
  });

  test('choosing_another_while_one_is_sending_sends_the_last', () async {
    final app = _App();
    final [first, second, third] = [
      for (var i = 0; i < 3; i++) await app.pick(),
    ];
    final hold = app.api.hold('setCover');
    final sending = app.photos.send('swap', first);
    await app.photos.send('swap', second);
    await app.photos.send('swap', third);
    expect(app.sent, [first.path], reason: 'never beside one another');
    expect(_isKept(first), isTrue, reason: 'it is still being sent');
    expect(_isKept(second), isFalse);

    hold.complete();
    await sending;
    expect(app.sent, [first.path, third.path]);
    expect(app.shown?.change, third);
    expect(app.shown?.isSaved, isTrue);
    expect(_isKept(first) || _isKept(third), isFalse);
  });

  test('going back to the photo being sent forgets the other', () async {
    final app = _App();
    final [first, second] = [await app.pick(), await app.pick()];
    final hold = app.api.hold('setCover');
    final sending = app.photos.send('swap', first);
    await app.photos.send('swap', second);
    await app.photos.send('swap', first);
    expect(_isKept(second), isFalse);
    hold.complete();
    await sending;
    expect(app.sent, [first.path]);
  });

  test('another photo in place of a failed one', () async {
    final app = _App();
    final [first, second] = [await app.pick(), await app.pick()];
    app.api.failures['setCover'] = _offline;
    await app.photos.send('swap', first);
    await app.photos.send('swap', second);
    expect(_isKept(first), isFalse);
    expect(_isKept(second), isTrue);

    app.photos.drop('swap');
    expect(app.shown, isNull);
    expect(_isKept(second), isFalse);
  });

  test('a photo given up while it is sent is kept until the answer', () async {
    final app = _App();
    final [first, second] = [await app.pick(), await app.pick()];
    final hold = app.api.hold('setCover');
    final sending = app.photos.send('swap', first);
    await app.photos.send('swap', second);
    app.photos.drop('swap');
    expect(app.shown, isNull);
    expect(_isKept(first), isTrue);
    expect(_isKept(second), isFalse);

    app.api.failures['setCover'] = _offline;
    hold.complete();
    await sending;
    expect(app.sent, [first.path]);
    expect(app.shown, isNull, reason: 'nobody wants it sent again');
    expect(_isKept(first), isFalse);
  });

  test('one given up too late still says that it was added', () async {
    final app = _App();
    final photo = await app.pick();
    final hold = app.api.hold('setCover');
    final sending = app.photos.send('swap', photo);
    app.photos.drop('swap');
    hold.complete();
    await sending;
    expect(app.shown?.isSaved, isTrue);
    expect(_isKept(photo), isFalse);
  });

  test('sign_out_forgets_the_photo', () async {
    final app = _App();
    final [failed, sending, waiting] = [
      for (var i = 0; i < 3; i++) await app.pick(),
    ];
    app.api.failures['setCover'] = _offline;
    await app.photos.send('other', failed);
    app.api.failures.clear();
    final hold = app.api.hold('setCover');
    final late = app.photos.send('swap', sending);
    await app.photos.send('swap', waiting);

    app.signIn(null);
    await pumpEventQueue();
    // With nobody looking at the photos.
    expect(_isKept(failed) || _isKept(waiting), isFalse);
    expect(_isKept(sending), isTrue, reason: 'it is still being sent');
    expect(app.container.read(eventPhotosProvider), isEmpty);

    app.signIn('amy');
    final mark = app.container.read(eventChangesProvider.notifier).mark();
    hold.complete();
    await late;
    expect(app.container.read(eventPhotosProvider), isEmpty);
    expect(app.sent, hasLength(2), reason: 'the waiting one is not sent');
    expect(_isKept(sending), isFalse);
    expect(
      app.container.read(eventChangesProvider.notifier).since(mark),
      isEmpty,
      reason: 'a late answer is ignored, even for the same member',
    );
  });

  test('an answer in the same moment as a sign-out is ignored', () async {
    final app = _App();
    final [first, second] = [await app.pick(), await app.pick()];
    final hold = app.api.hold('setCover');
    final sending = app.photos.send('swap', first);
    await app.photos.send('swap', second);
    hold.complete();
    app.signIn('ben');
    await sending;
    expect(app.sent, [first.path]);
    expect(app.shown, isNull);
    expect(_isKept(first) || _isKept(second), isFalse);
  });

  test('a photo of an event still being published', () async {
    final app = _App();
    final [first, second] = [await app.pick(), await app.pick()];
    await app.photos.sender()('swap', first);
    expect(app.sent, [first.path]);

    final send = app.photos.sender();
    app.signIn('ben');
    await send('swap', second);
    expect(app.sent, [first.path], reason: 'it was not ben’s');
    expect(_isKept(second), isFalse);
  });

  group('the event', () {
    Future<_App> open() async {
      final app = _App()
        ..api.detailResult = anEvent(upcoming: [aDate(1)])
        ..api.coverResult = anEvent(
          upcoming: [aDate(1)],
        ).copyWith(coverUrl: 'new.jpg')
        ..api.listResult = CursorPage(items: [aCard(1)]);
      app.container
        ..listen(eventDetailProvider('swap', 'amy'), (_, _) {})
        ..listen(eventsListProvider(const EventFilters(), 'amy'), (_, _) {});
      await pumpEventQueue();
      return app;
    }

    EventDetail page(_App app) =>
        app.container.read(eventDetailProvider('swap', 'amy')).requireValue;

    test('shows the photo on its page and in the list', () async {
      final app = await open();
      final list = app.api.hold('list');
      await app.photos.send('swap', await app.pick());
      expect(page(app).coverUrl, 'new.jpg');
      final rows = app.container
          .read(eventsListProvider(const EventFilters(), 'amy'))
          .requireValue
          .items;
      expect(rows.single.event.coverUrl, 'new.jpg');
      list.complete();
      await pumpEventQueue();
    });

    test('loses the one taken off', () async {
      final app = await open();
      await app.photos.send('swap', await app.pick());
      app.api.coverResult = anEvent(upcoming: [aDate(1)]);
      await app.photos.send('swap', const PhotoChange.remove());
      expect(app.sent.last, 'removeCover');
      expect(page(app).coverUrl, isNull);
      expect(app.shown?.isSaved, isTrue);
    });

    test('keeps what was changed while the photo was sent', () async {
      final app = await open();
      final hold = app.api.hold('setCover');
      final sending = app.photos.send('swap', await app.pick());
      app.container.read(eventChangesProvider.notifier)
        ..add(
          EventReplaced(
            anEvent(status: EventStatus.cancelled, upcoming: [aDate(1)]),
          ),
        )
        ..add(
          const DateChanged(
            slug: 'swap',
            date: 'd1',
            attendingCount: 7,
            myReply: Reply.attending,
            replyKnown: true,
          ),
        );
      hold.complete();
      await sending;
      expect(page(app).status, EventStatus.cancelled);
      expect(page(app).upcomingDates.single.attendingCount, 7);
      expect(page(app).coverUrl, 'new.jpg');
    });

    test('an_edit_read_before_the_photo_keeps_the_photo', () async {
      final app = await open();
      final changes = app.container.read(eventChangesProvider.notifier);
      // The edit is asked for, then the photo, which is answered first.
      final mark = changes.mark();
      await app.photos.send('swap', await app.pick());
      final answer = anEvent(title: 'Renamed', upcoming: [aDate(1)]);
      final edited = eventWithChanges(answer, changes.since(mark))!;
      expect(edited.title, 'Renamed');
      expect(edited.coverUrl, 'new.jpg');
      changes.add(EventReplaced(edited));
      expect(page(app).title, 'Renamed');
      expect(page(app).coverUrl, 'new.jpg');
    });

    test('a photo read before an edit keeps the edit', () async {
      final app = await open();
      final hold = app.api.hold('setCover');
      final sending = app.photos.send('swap', await app.pick());
      app.container
          .read(eventChangesProvider.notifier)
          .add(EventReplaced(anEvent(title: 'Renamed', upcoming: [aDate(1)])));
      hold.complete();
      await sending;
      expect(page(app).title, 'Renamed');
      expect(page(app).coverUrl, 'new.jpg');
    });

    test('that is gone takes its photos with it', () async {
      final app = await open();
      final [first, second] = [await app.pick(), await app.pick()];
      app.api.failures['setCover'] = _gone;
      final sending = app.photos.send('swap', first);
      await app.photos.send('swap', second);
      await sending;
      expect(app.sent, [first.path]);
      expect(app.shown, isNull);
      expect(_isKept(first) || _isKept(second), isFalse);
      expect(
        app.container.read(eventDetailProvider('swap', 'amy')).error,
        isA<EventFailure>().having((e) => e.kind, 'kind', FailureKind.gone),
      );
    });
  });
}

/// The photos the app keeps now.
Set<String> _copies() => {
  for (final entry in Directory.systemTemp.listSync())
    if (entry.path.contains('event_photo_')) entry.path,
};
