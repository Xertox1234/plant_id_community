import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/host_news.dart';
import 'package:plant_community_mobile/features/events/screens/event_screen.dart';
import 'package:plant_community_mobile/features/events/services/event_photos.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/event_parts.dart';
import 'package:plant_community_mobile/features/events/widgets/photo_notice.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_notice.dart';

import '../../forum/support/forum_test_support.dart';
import '../support/event_builders.dart';
import '../support/fake_events_api.dart';
import '../support/phone_matrix.dart';

class _Viewer extends Notifier<String?> {
  @override
  String? build() => 'amy';

  void set(String? viewer) => state = viewer;
}

final _viewer = NotifierProvider<_Viewer, String?>(_Viewer.new);

const _slug = 'swap-ab12cd';
// No file is behind these: nothing here is really sent.
const _photo = PhotoChange.to('/photos/one.jpg');
const _offline = EventFailure(
  FailureKind.offline,
  'Check your connection and try again.',
);
const _refused = EventFailure(
  FailureKind.refused,
  'Check this value.',
  status: 400,
  code: 'invalid',
);

EventDetail _event({String? coverUrl, bool canEdit = true}) => EventDetail(
  slug: _slug,
  title: 'Riverside Farmers Market',
  coverUrl: coverUrl,
  category: testCategory,
  timezone: 'America/Edmonton',
  host: const MemberCard(username: 'riverside_market'),
  startDate: '2026-12-26',
  endDate: '2026-12-26',
  canEdit: canEdit,
);

/// The event's page, with its host signed in.
class _App {
  _App({EventDetail? event}) {
    api
      ..detailResult = event ?? _event()
      ..coverResult = _event(coverUrl: 'https://media.test/new.jpg');
    addTearDown(container.dispose);
  }

  final api = FakeEventsApi();
  final picker = FakeForumImagePicker();
  late final container = ProviderContainer(
    overrides: [
      eventsApiProvider.overrideWithValue(api),
      forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
      viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
      eventsClockProvider.overrideWithValue(
        () => DateTime.utc(2026, 12, 25, 18),
      ),
      userProfileServiceProvider.overrideWith(
        () => FakeUserProfileService(username: 'riverside_market'),
      ),
      eventPhotoPickerProvider.overrideWithValue(picker),
    ],
  );

  EventPhotos get photos => container.read(eventPhotosProvider.notifier);

  void tell(HostNews news) =>
      container.read(pendingHostNewsProvider.notifier).tell(_slug, news);

  List<Object?> get sent => [
    for (final call in api.callsTo('setCover')) call.args.last,
  ];
}

Future<void> _wait(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _pump(
  WidgetTester tester,
  _App app, {
  TestPhone phone = usualPhone,
}) async {
  tester.view.physicalSize = Size(phone.width, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: app.container,
      child: MaterialApp(
        theme: AppTheme.build(phone.brightness, AppDensity.cozy),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(phone.scale)),
          child: child!,
        ),
        home: const EventScreen(slug: _slug),
      ),
    ),
  );
  await _wait(tester);
}

/// The notice's one line, when it has no buttons.
String? _line(WidgetTester tester) => tester
    .widgetList<CanopyNotice>(find.byType(CanopyNotice))
    .singleOrNull
    ?.message;

Trouble _trouble(WidgetTester tester) => tester.widget(find.byType(Trouble));

String? _cover(WidgetTester tester) =>
    tester.widget<EventCover>(find.byType(EventCover)).url;

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await _wait(tester);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('nothing to say, nothing shown', (tester) async {
    await _pump(tester, _App());
    expect(_line(tester), isNull);
    expect(find.byType(Trouble), findsNothing);
    expect(tester.getSize(find.byType(PhotoNotice)).height, 0);
  });

  testWidgets('says that the event is live, once', (tester) async {
    final app = _App()..tell(HostNews.published);
    await _pump(tester, app);
    expect(_line(tester), 'Your event is live.');

    await tester.pumpWidget(const SizedBox());
    await _pump(tester, app);
    expect(_line(tester), isNull);
  });

  testWidgets('says that its thread was not created, photo or not', (
    tester,
  ) async {
    final app = _App()..tell(HostNews.publishedWithoutThread);
    final hold = app.api.hold('setCover');
    app.photos.send(_slug, _photo);
    await _pump(tester, app);
    const live = 'Your event is live. The forum thread wasn’t created.';
    expect(_line(tester), '$live Adding your photo…');

    hold.complete();
    await _wait(tester);
    expect(_line(tester), live);
  });

  testWidgets('adds the photo when it arrives', (tester) async {
    final app = _App()..tell(HostNews.published);
    final hold = app.api.hold('setCover');
    app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(_line(tester), 'Your event is live. Adding your photo…');
    expect(_cover(tester), isNull);

    hold.complete();
    await _wait(tester);
    expect(_line(tester), 'Your event is live.');
    expect(_cover(tester), 'https://media.test/new.jpg');
    expect(app.container.read(eventPhotosProvider), isEmpty);
  });

  testWidgets('create-photo: an_unusable_photo_offers_choose_another', (
    tester,
  ) async {
    final app = _App()
      ..tell(HostNews.published)
      ..api.failures['setCover'] = _refused;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(_trouble(tester).title, 'Your event is live');
    expect(_trouble(tester).lines, [
      'The photo wasn’t added. The server couldn’t use that photo.',
    ]);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Skip the photo'), findsOneWidget);

    // Another that will not do is told apart from the server's no.
    app.picker.throwOnPick = ApiException('That photo is over 10 MB.');
    await _tap(tester, 'Choose another');
    expect(_trouble(tester).lines, [
      'The photo wasn’t added. That photo is over 10 MB.',
    ]);

    // None picked changes nothing.
    app.picker.throwOnPick = null;
    await _tap(tester, 'Choose another');
    expect(_trouble(tester).lines.single, contains('10 MB'));
    expect(app.sent, [_photo.path]);
  });

  testWidgets('another photo is sent in its place', (tester) async {
    final app = _App()..api.failures['setCover'] = _refused;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    app.api.failures.clear();
    final folder = Directory.systemTemp.createTempSync('picked');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/other.jpg')
      ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 1]);
    app.picker.nextPath = file.path;

    // It is really copied, which takes real time.
    await tester.runAsync(() async {
      await tester.tap(find.text('Choose another'));
      await tester.pump();
      for (var i = 0; i < 200 && app.sent.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await _wait(tester);
    expect(app.sent, hasLength(2));
    expect(app.sent.last, endsWith('/photo.jpg'));
    expect(_line(tester), 'Your photo is added.');
    expect(_cover(tester), 'https://media.test/new.jpg');
  });

  testWidgets('another that fails at once has its own reason', (tester) async {
    final app = _App()..api.failures['setCover'] = _refused;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    app.picker.throwOnPick = ApiException('That photo is over 10 MB.');
    await _tap(tester, 'Choose another');
    expect(_trouble(tester).lines, ['That photo is over 10 MB.']);

    app.picker.throwOnPick = null;
    final folder = Directory.systemTemp.createTempSync('picked');
    addTearDown(() => folder.deleteSync(recursive: true));
    app.picker.nextPath = (File(
      '${folder.path}/other.jpg',
    )..writeAsBytesSync([0xFF, 0xD8, 0xFF, 1])).path;
    // No frame is built between the sending and the refusal.
    await tester.runAsync(() async {
      await tester.tap(find.text('Choose another'));
      for (
        var i = 0;
        i < 200 &&
            (app.sent.length < 2 ||
                app.container.read(eventPhotosProvider)[_slug]!.isSending);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await _wait(tester);
    addTearDown(() => app.photos.drop(_slug));
    expect(app.sent, hasLength(2));
    expect(_trouble(tester).lines, ['The server couldn’t use that photo.']);
  });

  testWidgets('a photo too large for the server is unusable too', (
    tester,
  ) async {
    final app = _App()
      ..api.failures['setCover'] = const EventFailure(
        FailureKind.refused,
        'Something went wrong. Try again.',
        status: 413,
      );
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(find.text('Choose another'), findsOneWidget);
  });

  testWidgets('says why it failed, and sends the same one again', (
    tester,
  ) async {
    final app = _App()
      ..tell(HostNews.saved)
      ..api.failures['setCover'] = _offline;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(_trouble(tester).title, 'Your changes are saved');
    expect(_trouble(tester).lines, [
      'The photo wasn’t added. Check your connection and try again.',
    ]);

    app.api.failures.clear();
    final hold = app.api.hold('setCover');
    await _tap(tester, 'Try again');
    expect(app.sent, [_photo.path, _photo.path]);
    expect(_line(tester), 'Your changes are saved. Adding your photo…');
    hold.complete();
    await _wait(tester);
    expect(_line(tester), 'Your changes are saved.');
    expect(_cover(tester), 'https://media.test/new.jpg');
  });

  testWidgets('still has the photo on another visit', (tester) async {
    final app = _App()..api.failures['setCover'] = _offline;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(_trouble(tester).title, 'The photo wasn’t added');
    expect(_trouble(tester).lines, ['Check your connection and try again.']);
  });

  testWidgets('can go without the photo', (tester) async {
    for (final (news, coverUrl, said) in [
      (HostNews.published, null, 'Your event is live.'),
      (null, null, 'No photo added.'),
      (null, 'https://media.test/old.jpg', 'The new photo wasn’t added.'),
    ]) {
      final app = _App(event: _event(coverUrl: coverUrl))
        ..api.failures['setCover'] = _refused;
      if (news != null) app.tell(news);
      await app.photos.send(_slug, _photo);
      await _pump(tester, app);
      await _tap(tester, 'Skip the photo');
      expect(_line(tester), said);
      expect(app.container.read(eventPhotosProvider), isEmpty);
      expect(_cover(tester), coverUrl);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('taking the photo off has its own words', (tester) async {
    final app = _App(event: _event(coverUrl: 'https://media.test/old.jpg'))
      ..api.failures['removeCover'] = _offline
      ..api.coverResult = _event();
    await app.photos.send(_slug, const PhotoChange.remove());
    await _pump(tester, app);
    expect(_trouble(tester).title, 'The photo wasn’t removed');
    expect(find.text('Keep the photo'), findsOneWidget);

    app.api.failures.clear();
    final hold = app.api.hold('removeCover');
    await _tap(tester, 'Try again');
    expect(_line(tester), 'Removing your photo…');
    hold.complete();
    await _wait(tester);
    expect(_line(tester), 'Your photo is removed.');
    expect(_cover(tester), isNull);
  });

  testWidgets('a removal given up keeps the photo', (tester) async {
    final app = _App(event: _event(coverUrl: 'https://media.test/old.jpg'))
      ..api.failures['removeCover'] = _refused;
    await app.photos.send(_slug, const PhotoChange.remove());
    await _pump(tester, app);
    await _tap(tester, 'Keep the photo');
    expect(_line(tester), 'The photo wasn’t changed.');
    expect(app.api.callsTo('detail'), hasLength(1));
  });

  testWidgets('one given up after a lost answer is looked for', (tester) async {
    final old = _event(coverUrl: 'https://media.test/old.jpg');
    for (final (change, before, after, said) in [
      (
        _photo,
        _event(),
        _event(coverUrl: 'https://media.test/new.jpg'),
        'We couldn’t confirm that the photo was added.',
      ),
      (
        const PhotoChange.remove(),
        old,
        _event(),
        'We couldn’t confirm that the photo was removed.',
      ),
    ]) {
      final app = _App(event: before);
      app.api.failures['setCover'] = app.api.failures['removeCover'] = _offline;
      await app.photos.send(_slug, change);
      await _pump(tester, app);
      // The server had saved it after all.
      app.api.detailResult = after;
      await _tap(
        tester,
        change.isRemoval ? 'Keep the photo' : 'Skip the photo',
      );
      expect(_line(tester), said);
      expect(_cover(tester), after.coverUrl);
      expect(app.container.read(eventPhotosProvider), isEmpty);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('news of an edit, on a page already open', (tester) async {
    final app = _App()..tell(HostNews.published);
    await _pump(tester, app);
    app.tell(HostNews.unchanged);
    await _wait(tester);
    expect(_line(tester), 'You didn’t change anything.');
    app.tell(HostNews.saved);
    await _wait(tester);
    expect(_line(tester), 'Your changes are saved.');
  });

  testWidgets('a photo changed from a form over the page', (tester) async {
    final app = _App()..tell(HostNews.published);
    await _pump(tester, app);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const Text('The form')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PhotoNotice), findsNothing);

    app.tell(HostNews.photo);
    await app.photos.send(_slug, _photo);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(_line(tester), 'Your photo is added.');
    expect(_cover(tester), 'https://media.test/new.jpg');
    expect(app.container.read(eventPhotosProvider), isEmpty);
    expect(app.container.read(pendingHostNewsProvider), isEmpty);
  });

  testWidgets('a photo the phone has cleared is not blamed on the server', (
    tester,
  ) async {
    final app = _App()
      ..api.failures['setCover'] = const FileSystemException('gone');
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(_trouble(tester).lines, ['That photo could no longer be read.']);
    expect(find.text('Choose another'), findsOneWidget);
  });

  testWidgets('only who can edit the event sees it', (tester) async {
    final app = _App(event: _event(canEdit: false))
      ..api.failures['setCover'] = _offline;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(find.byType(PhotoNotice), findsNothing);
    expect(find.byType(Trouble), findsNothing);
  });

  testWidgets('another account sees nothing of it', (tester) async {
    final app = _App()
      ..tell(HostNews.published)
      ..api.failures['setCover'] = _offline;
    await app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(find.byType(Trouble), findsOneWidget);
    app.container.read(_viewer.notifier).set('staff');
    await _wait(tester);
    await _wait(tester);
    expect(find.byType(PhotoNotice), findsOneWidget);
    expect(find.byType(Trouble), findsNothing);
    expect(_line(tester), isNull);
  });

  testWidgets('each step is announced', (tester) async {
    final handle = tester.ensureSemantics();
    final app = _App();
    final hold = app.api.hold('setCover');
    app.api.failures['setCover'] = _offline;
    app.photos.send(_slug, _photo);
    await _pump(tester, app);
    expect(
      tester.getSemantics(find.text('Adding your photo…')),
      isSemantics(isLiveRegion: true, label: 'Adding your photo…'),
    );
    hold.complete();
    await _wait(tester);
    expect(
      tester.getSemantics(find.text('The photo wasn’t added')),
      isSemantics(
        isLiveRegion: true,
        label: 'The photo wasn’t added\nCheck your connection and try again.',
      ),
    );
    handle.dispose();
  });

  group('fits', () {
    final states = <String, Future<void> Function(_App)>{
      'being sent': (app) async {
        app
          ..tell(HostNews.saved)
          ..api.hold('setCover')
          ..photos.send(_slug, _photo);
      },
      'unusable': (app) {
        app
          ..tell(HostNews.saved)
          ..api.failures['setCover'] = _refused;
        return app.photos.send(_slug, _photo);
      },
      'without its thread too': (app) {
        app
          ..tell(HostNews.publishedWithoutThread)
          ..api.failures['setCover'] = _offline;
        return app.photos.send(_slug, _photo);
      },
      'not removed': (app) {
        app.api.failures['removeCover'] = _offline;
        return app.photos.send(_slug, const PhotoChange.remove());
      },
      'added': (app) => app.photos.send(_slug, _photo),
    };
    for (final phone in testPhones) {
      for (final MapEntry(:key, value: arrange) in states.entries) {
        testWidgets('$key, ${phoneName(phone)}', (tester) async {
          final app = _App();
          await arrange(app);
          await _pump(tester, app, phone: phone);
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byType(PhotoNotice)).height,
            greaterThan(40),
          );
          await expectAccessible(tester);
        });
      }
    }
  });
}
