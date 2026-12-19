import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/home_today.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';

import 'support/home_test_support.dart';

void main() {
  // Saturday.
  final now = DateTime(2026, 12, 19, 10);
  DateTime inDays(int n) => DateTime(2026, 12, 19 + n, 17);

  final monstera = plant('m', common: 'Monstera', tasks: [water(inDays(0))]);
  final denied = FirebaseException(plugin: 'x', code: 'permission-denied');

  group('homeScreenKind', () {
    HomeScreenKind kind(
      String? uid,
      MyPlantsView view, {
      bool timedOut = false,
    }) => homeScreenKind(uid: uid, view: view, emptyCacheTimedOut: timedOut);

    test('signed out is the new-user screen', () {
      expect(kind(null, viewOf([monstera], now)), HomeScreenKind.newUser);
    });
    test('permission-denied with no plants asks to verify the email', () {
      expect(
        kind('u', viewOf([], now, loaded: false, error: denied)),
        HomeScreenKind.verifyEmail,
      );
    });
    test('another error before the first snapshot is a load error', () {
      expect(
        kind('u', viewOf([], now, loaded: false, error: Exception())),
        HomeScreenKind.loadError,
      );
    });
    test('an error with plants on screen still shows Today', () {
      expect(
        kind('u', viewOf([monstera], now, error: Exception())),
        HomeScreenKind.today,
      );
    });
    test('not loaded is loading', () {
      expect(kind('u', viewOf([], now, loaded: false)), HomeScreenKind.loading);
    });
    test('an empty cached snapshot is loading', () {
      expect(
        kind('u', viewOf([], now, fromCache: true)),
        HomeScreenKind.loading,
      );
    });
    test('an empty cached snapshot that timed out is the new-user screen', () {
      expect(
        kind('u', viewOf([], now, fromCache: true), timedOut: true),
        HomeScreenKind.newUser,
      );
    });
    test('an empty server snapshot is the new-user screen', () {
      expect(kind('u', viewOf([], now)), HomeScreenKind.newUser);
    });
    test('one plant is Today', () {
      expect(kind('u', viewOf([monstera], now)), HomeScreenKind.today);
    });
  });

  group('homeHeadline', () {
    test('one plant due is named', () {
      expect(
        homeHeadline(viewOf([monstera], now)),
        'Monstera needs you today.',
      );
    });
    test('the first name is appended', () {
      expect(
        homeHeadline(viewOf([monstera], now), displayName: 'Sam Lee'),
        'Monstera needs you today, Sam.',
      );
    });
    test('a plant with both tasks due counts once', () {
      final both = plant(
        'm',
        common: 'Monstera',
        tasks: [water(inDays(0)), feed(inDays(-1))],
      );
      expect(homeHeadline(viewOf([both], now)), 'Monstera needs you today.');
    });
    test('two plants are counted in words', () {
      final b = plant('p', common: 'Pothos', tasks: [water(inDays(0))]);
      expect(
        homeHeadline(viewOf([monstera, b], now)),
        'Two plants need you today.',
      );
    });
    test('eleven plants are counted in digits', () {
      final eleven = [
        for (var i = 0; i < 11; i++)
          plant('p$i', common: 'P$i', tasks: [water(inDays(0))]),
      ];
      expect(
        homeHeadline(viewOf(eleven, now), displayName: 'Sam'),
        '11 plants need you today, Sam.',
      );
    });
    test('nothing due takes no name', () {
      final later = plant('p', common: 'Pothos', tasks: [water(inDays(3))]);
      expect(
        homeHeadline(viewOf([later], now), displayName: 'Sam'),
        'Nothing to do today.',
      );
    });
    test('a blank display name is ignored', () {
      expect(
        homeHeadline(viewOf([monstera], now), displayName: '  '),
        'Monstera needs you today.',
      );
    });
  });

  group('homeStandfirst', () {
    final fig = plant(
      'f',
      common: 'Fiddle-leaf fig',
      tasks: [water(inDays(3))],
    );

    test('null when something is due', () {
      expect(homeStandfirst(viewOf([monstera, fig], now), now), isNull);
    });
    test('names the soonest upcoming plant and its weekday', () {
      final later = plant('p', common: 'Pothos', tasks: [water(inDays(5))]);
      expect(
        homeStandfirst(viewOf([later, fig], now), now),
        'Next up: Fiddle-leaf fig on Tuesday.',
      );
    });
    test('says tomorrow for tomorrow', () {
      final p = plant('p', common: 'Pothos', tasks: [water(inDays(1))]);
      expect(
        homeStandfirst(viewOf([p], now), now),
        'Next up: Pothos tomorrow.',
      );
    });
    test('gives the date when a week or more away', () {
      final p = plant('p', common: 'Pothos', tasks: [water(inDays(10))]);
      expect(
        homeStandfirst(viewOf([p], now), now),
        'Next up: Pothos on 29 Dec.',
      );
    });
    test('null when nothing is upcoming', () {
      expect(homeStandfirst(viewOf([plant('p')], now), now), isNull);
    });
  });

  group('plantNeedingLook', () {
    test('null when every plant is well', () {
      expect(
        plantNeedingLook([plant('a'), plant('b', status: 'thriving')]),
        isNull,
      );
    });
    test('a default health is never shown', () {
      expect(plantNeedingLook([plant('a', status: 'diseased')]), isNull);
    });
    test('struggling comes before diseased', () {
      final got = plantNeedingLook([
        plant('a', status: 'diseased', source: 'scan'),
        plant('b', status: 'struggling', source: 'manual'),
      ]);
      expect(got!.plant.uuid, 'b');
      expect(got.others, 1);
    });
    test('the later health wins a tie', () {
      final got = plantNeedingLook([
        plant(
          'a',
          status: 'fair',
          source: 'scan',
          healthAt: DateTime(2026, 12, 1),
        ),
        plant(
          'b',
          status: 'diseased',
          source: 'scan',
          healthAt: DateTime(2026, 12, 9),
        ),
        plant('c', status: 'fair', source: 'scan'),
      ]);
      expect(got!.plant.uuid, 'b');
      expect(got.others, 2);
    });
    test('an unknown status ranks after fair', () {
      final got = plantNeedingLook([
        plant('a', status: 'odd', source: 'scan'),
        plant('b', status: 'fair', source: 'scan'),
        plant('c'),
      ]);
      expect(got!.plant.uuid, 'b');
      expect(got.others, 1);
    });
  });

  group('weekRows', () {
    test('a task 8 days away is left out', () {
      final p = plant('p', tasks: [water(inDays(8)), feed(inDays(7))]);
      final rows = weekRows(viewOf([p], now), now);
      expect(rows.map((r) => r.task.taskType), ['fertilizing']);
    });
    test('at most the soonest four', () {
      final plants = [
        for (var i = 5; i >= 1; i--) plant('p$i', tasks: [water(inDays(i))]),
      ];
      final rows = weekRows(viewOf(plants, now), now);
      expect(rows.map((r) => r.plant.uuid), ['p1', 'p2', 'p3', 'p4']);
    });
  });
}
