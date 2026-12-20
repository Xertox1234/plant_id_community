import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/widgets/next_up_card.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

import 'support/home_test_support.dart';

final _now = DateTime(2026, 12, 19, 10);
DateTime _inDays(int n) => DateTime(2026, 12, 19 + n, 17);

DueCare _next({
  String common = 'Golden pothos',
  String latin = 'Epipremnum aureum',
  String? photoUrl,
  int days = 1,
  bool feeding = false,
  int? wateringDays = 7,
  List<PendingRescan> rescans = const [],
}) {
  final task = feeding ? feed(_inDays(days)) : water(_inDays(days));
  return DueCare(
    plant: plant(
      'p',
      common: common,
      latin: latin,
      photoUrl: photoUrl,
      wateringDays: wateringDays,
      tasks: [task],
      rescans: rescans,
    ),
    task: task,
  );
}

Widget _card(
  DueCare next, {
  HomeNav? nav,
  RecordingOutbox? outbox,
  double textScale = 1,
  Brightness brightness = Brightness.light,
}) => wrapHome(
  SingleChildScrollView(
    padding: const EdgeInsets.all(20),
    child: NextUpCard(next: next, now: _now),
  ),
  nav: nav,
  textScale: textScale,
  brightness: brightness,
  overrides: [
    myPlantsOutboxProvider.overrideWithValue(outbox ?? RecordingOutbox()),
  ],
);

void main() {
  testWidgets('names the plant, when its care comes and how often', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_next()));
    expect(find.text('Next up · tomorrow'), findsOneWidget);
    expect(find.text('Golden pothos'), findsOneWidget);
    expect(find.text('Epipremnum aureum'), findsOneWidget);
    expect(find.text('Water every 7 days'), findsOneWidget);
    expect(find.text('Water early'), findsOneWidget);
  });

  testWidgets('a later feeding', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_next(days: 4, feeding: true)));
    expect(find.text('Next up · in 4 days'), findsOneWidget);
    expect(find.text('Feed early'), findsOneWidget);
  });

  testWidgets('a Latin-only name is not shown twice', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_next(common: '')));
    expect(find.text('Epipremnum aureum'), findsOneWidget);
  });

  testWidgets('Watered logs through the outbox and offers Undo', (
    tester,
  ) async {
    setPhone(tester);
    final outbox = RecordingOutbox();
    final nav = HomeNav();
    await tester.pumpWidget(_card(_next(), outbox: outbox, nav: nav));
    await tester.tap(find.byKey(NextUpCard.logKey));
    await tester.pump();
    final sent = outbox.sent.single as LogCare;
    expect(sent.plant, 'p');
    expect(sent.activity, 'watering');
    expect(find.text('Watered Golden pothos'), findsOneWidget);
    expect(nav.location, '/home');
    // Let the Undo snack bar's timer run out.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('the card opens the plant', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_card(_next(), nav: nav));
    await tester.tap(find.text('Golden pothos'));
    await tester.pumpAndSettle();
    expect(nav.location, '/my-plants/p');
  });

  testWidgets('no photo: says how it gets one and opens a check of it', (
    tester,
  ) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_card(_next(), nav: nav));
    expect(find.text('Check it with a photo'), findsOneWidget);
    expect(
      find.text('No photo yet. A check you keep adds one.'),
      findsOneWidget,
    );
    final button = find.byKey(NextUpCard.takePhotoKey);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(nav.location, '/camera?mode=diagnose&plant=p');
  });

  testWidgets('no photo, check already running: no second check', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(
      _card(_next(rescans: [const PendingRescan(scanUuid: 's1')])),
    );
    expect(find.byKey(NextUpCard.takePhotoKey), findsNothing);
    expect(find.text('Health check in progress'), findsOneWidget);
  });

  testWidgets('with a photo: no photo prompt', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(
      _card(_next(photoUrl: 'https://api.test/media/p.jpg')),
    );
    expect(find.byKey(NextUpCard.takePhotoKey), findsNothing);
    expect(find.textContaining('No photo yet'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('${brightness.name}: a long name holds at 375 wide, text 1.5', (
      tester,
    ) async {
      setPhone(tester, width: 375, height: 812);
      await tester.pumpWidget(
        _card(
          _next(
            common: '',
            latin: "Zamioculcas zamiifolia 'Raven' variegata longname",
          ),
          textScale: 1.5,
          brightness: brightness,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }
}
