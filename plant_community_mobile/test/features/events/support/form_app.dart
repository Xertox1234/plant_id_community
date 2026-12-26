// The event form in the app's own router, over a fake server.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/event_photos.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/events/widgets/form_fields.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_sync_store.dart';
import 'package:plant_community_mobile/features/forum/services/forum_unlock_store.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';

import '../../forum/support/forum_test_support.dart';
import 'event_builders.dart';
import 'fake_events_api.dart';
import 'phone_matrix.dart';

const formSlug = 'river-ab12cd';

const formOptions = EventOptions(
  canCreate: true,
  hasHosted: true,
  categories: [
    EventCategory(slug: 'farmers-market', name: 'Farmers market'),
    EventCategory(slug: 'market', name: 'Market'),
    EventCategory(slug: 'store-promo', name: 'Store promo'),
    EventCategory(slug: 'other', name: 'Other'),
  ],
  countries: [
    EventCountry(
      code: 'CA',
      name: 'Canada',
      regions: [
        EventRegion(code: 'AB', name: 'Alberta'),
        EventRegion(code: 'BC', name: 'British Columbia'),
      ],
    ),
    EventCountry(
      code: 'US',
      name: 'United States',
      regions: [EventRegion(code: 'WA', name: 'Washington')],
    ),
  ],
);

final _dates = [
  aMockDate('r1', start: '2027-01-02T09:00', end: '2027-01-02T15:00'),
  aMockDate('r2', start: '2027-01-09T09:00', end: '2027-01-09T15:00'),
];

/// The weekly market of the mockup's edit form.
EventDetail aHostedEvent({
  String slug = formSlug,
  String title = 'Riverside Farmers Market',
  EventStatus status = EventStatus.live,
  List<EventDateRow>? dates,
  String? coverUrl,
  bool canEdit = true,
  bool isRepeating = true,
  List<int> weekdays = const [5],
}) {
  final upcoming = dates ?? _dates;
  return EventDetail(
    slug: slug,
    title: title,
    category: formOptions.categories.first,
    coverUrl: coverUrl,
    venueName: 'Riverside Community Hall',
    address: '1180 Bow Trail',
    city: 'Calgary',
    region: 'AB',
    country: 'CA',
    timezone: 'America/Edmonton',
    host: const MemberCard(username: 'riverside_market'),
    description:
        'Thirty local growers and makers, every Saturday through the winter.'
        '\n\nFree parking behind the hall. Dogs on leads are welcome.',
    startDate: '2026-12-26',
    startTime: '09:00',
    endDate: '2026-12-26',
    endTime: '15:00',
    repeat: isRepeating
        ? EventRepeat(interval: 1, weekdays: weekdays, until: '2027-04-24')
        : null,
    status: status,
    canEdit: canEdit,
    nextDate: upcoming.firstOrNull,
    upcomingDates: upcoming,
    upcomingDatesCount: upcoming.length,
  );
}

class FormApp {
  /// With [auth], whoever signs in there is the viewer. Without, [viewer] is.
  /// It is always [now], unless a [clock] tells the time. [unlocks] are the
  /// forum unlocks kept on the phone.
  FormApp({
    FakeEventsApi? api,
    ForumUnlockStore? unlocks,
    String? viewer = 'amy',
    EventOptions options = formOptions,
    String zone = 'America/Edmonton',
    FakeAuthService? auth,
    String username = 'riverside_market',
    DateTime? now,
    DateTime Function()? clock,
  }) : api = api ?? FakeEventsApi() {
    this.api
      ..optionsResult = options
      ..detailResult = aHostedEvent();
    container = ProviderContainer(
      overrides: [
        authServiceProvider.overrideWith(
          () => auth ?? FakeAuthService(loggedIn: viewer != null),
        ),
        eventsApiProvider.overrideWithValue(this.api),
        if (unlocks != null)
          forumUnlockStoreProvider.overrideWithValue(unlocks),
        if (auth == null)
          forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
        _viewer.overrideWith(() => _Viewer(viewer)),
        viewerZoneProvider.overrideWith((ref) async => zone),
        eventsClockProvider.overrideWithValue(
          clock ?? () => now ?? DateTime.utc(2027, 1, 8, 18),
        ),
        eventPhotoPickerProvider.overrideWithValue(picker),
        forumApiProvider.overrideWithValue(forum),
        ...liveTestOverrides(live),
        // The live connection is made only with a session.
        apiServiceProvider.overrideWithValue(
          ApiService(
            baseUrl: 'http://localhost:8000/api/v1',
            authToken: viewer == null ? null : 'test-jwt',
          ),
        ),
        forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        userProfileServiceProvider.overrideWith(
          () => FakeUserProfileService(username: username),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(appRouterProvider, (_, _) {});
    router = container.read(appRouterProvider);
  }

  static final _viewer = NotifierProvider<_Viewer, String?>(
    () => _Viewer(null),
  );

  final FakeEventsApi api;
  final forum = FakeForumApi();
  final live = FakeLiveConnector();
  final picker = FakeForumImagePicker();
  late final ProviderContainer container;
  late final GoRouter router;

  void signIn(String? viewer) => container.read(_viewer.notifier).set(viewer);

  /// The page in view.
  String get at => router.state.uri.toString();

  List<Map<String, Object?>> get bodies => [
    for (final call in api.callsTo('create'))
      call.args.first! as Map<String, Object?>,
  ];
  List<String> get keys => [
    for (final call in api.callsTo('create')) call.args.last! as String,
  ];
  List<Object?> get updates => [
    for (final call in api.callsTo('update')) call.args.last,
  ];

  /// Has the picker give a real picture.
  void hasPhoto() {
    final folder = Directory.systemTemp.createTempSync('picked');
    addTearDown(() {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    });
    picker.nextPath = (File(
      '${folder.path}/mine.png',
    )..writeAsBytesSync(_png)).path;
  }
}

/// One pixel.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

class _Viewer extends Notifier<String?> {
  _Viewer(this._first);

  final String? _first;

  @override
  String? build() => _first;

  void set(String? viewer) => state = viewer;
}

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

/// Opens the app on the tab at [path].
Future<void> pumpTab(
  WidgetTester tester,
  FormApp app,
  String path, {
  TestPhone phone = usualPhone,
  double height = 852,
}) async {
  tester.view.physicalSize = Size(phone.width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: app.container,
      child: MaterialApp.router(
        theme: AppTheme.build(phone.brightness, AppDensity.cozy),
        routerConfig: app.router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(phone.scale)),
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    ),
  );
  app.router.go(path);
  await settle(tester);
}

/// Opens [form] over the list, or over the event's page.
Future<void> pumpForm(
  WidgetTester tester,
  FormApp app, {
  String form = newEventPath,
  String under = AppRoutes.events,
  TestPhone phone = usualPhone,
  double height = 852,
}) async {
  await pumpTab(tester, app, AppRoutes.events, phone: phone, height: height);
  if (under != AppRoutes.events) {
    unawaited(app.router.push(under));
    await settle(tester);
  }
  unawaited(app.router.push(form));
  await settle(tester);
}

Future<void> press(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await settle(tester);
}

/// The input called [label].
Finder field(String label) => find.byWidgetPredicate(
  (w) =>
      w is FormWords && w.label == label ||
      w is FormPick && (w.name ?? w.label) == label ||
      w is FormSwitch && w.label == label,
);

Future<void> type(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(field(label));
  await tester.enterText(
    find.descendant(of: field(label), matching: find.byType(TextField)),
    text,
  );
  await tester.pump();
}

/// Opens what [label] is picked from, and picks [choice].
Future<void> pick(WidgetTester tester, String label, String choice) async {
  await press(tester, field(label));
  await press(tester, find.text(choice).last);
}

/// A new event with all it needs.
Future<void> fillIn(WidgetTester tester) async {
  await type(tester, 'Name', 'Northside Winter Market');
  await press(tester, find.text('Farmers market'));
  await type(tester, 'Venue', 'Northside Curling Club');
  await type(tester, 'City', 'Calgary');
  await pick(tester, 'Province or state', 'Alberta');
}

String valueOf(WidgetTester tester, String label) =>
    tester.widget<FormPick>(field(label)).value;

String textOf(WidgetTester tester, String label) => tester
    .widget<TextField>(
      find.descendant(of: field(label), matching: find.byType(TextField)),
    )
    .controller!
    .text;
