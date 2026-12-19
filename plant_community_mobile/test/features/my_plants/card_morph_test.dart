import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/screens/my_plants_screen.dart';
import 'package:plant_community_mobile/features/my_plants/screens/plant_screen.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/card_morph_page.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/plant_tile.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:plant_community_mobile/shared/widgets/api_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/private_photo_cache.dart';
import 'support/my_plants_test_support.dart';

final _morning = DateTime(2026, 12, 18, 9);

/// A phone's insets: the status bar above, the home indicator below.
const _insets = EdgeInsets.only(top: 47, bottom: 34);

const _flying = ValueKey('morph-flying-photo');
const _card = ValueKey('morph-card');

/// The My Plants tab at `/collection` with the real `/my-plants/:uuid`
/// page (a [CardMorphPage]) over it.
class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;
  final firestore = FakeFirebaseFirestore();
  late GoRouter router;

  Future<void> pump({
    Size size = const Size(375, 812),
    bool reduceMotion = false,
    bool openPlant = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    await firestore
        .collection('users')
        .doc(uid)
        .collection('my_plants')
        .doc(monsteraId)
        .set(mirrorDoc(photoUrl: null));
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    router = GoRouter(
      initialLocation: openPlant
          ? myPlantPath(monsteraId)
          : AppRoutes.collection,
      routes: [
        GoRoute(
          path: AppRoutes.collection,
          builder: (_, _) => MyPlantsScreen(now: () => _morning),
        ),
        GoRoute(
          path: AppRoutes.myPlant,
          pageBuilder: (context, state) => CardMorphPage.forRoute(
            context,
            state,
            PlantScreen(
              uuid: state.pathParameters['uuid']!,
              now: () => _morning,
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWithValue(uid),
          firebaseFirestoreProvider.overrideWithValue(firestore),
          apiServiceProvider.overrideWithValue(FlushApi()),
          myPlantsClockProvider.overrideWithValue(() => _morning),
          privatePhotoCacheManagerProvider.overrideWithValue(FakePhotoCache()),
          undecidedScansProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp.router(
          theme: AppTheme.build(Brightness.light, AppDensity.cozy),
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: _insets,
              viewPadding: _insets,
              disableAnimations: reduceMotion,
            ),
            child: child!,
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.pumpAndSettle();
  }

  Finder get tile => find.byType(PlantTile);

  Rect get tilePhoto =>
      tester.getRect(find.byKey(PlantTile.photoKeyFor(monsteraId)));

  bool get tileShown => tester
      .widget<Visibility>(
        find.descendant(of: tile, matching: find.byType(Visibility)).first,
      )
      .visible;

  /// Taps the tile and pumps the first frame of the pushed page.
  Future<void> open() async {
    await tester.tap(tile);
    await tester.pump();
    await tester.pump();
  }

  Rect photoEnd(Size size) => PlantScreen.photoRectFor(size, _insets);
}

void _expectRect(Rect actual, Rect expected) {
  expect(actual.left, moreOrLessEquals(expected.left, epsilon: 0.5));
  expect(actual.top, moreOrLessEquals(expected.top, epsilon: 0.5));
  expect(actual.width, moreOrLessEquals(expected.width, epsilon: 0.5));
  expect(actual.height, moreOrLessEquals(expected.height, epsilon: 0.5));
}

void main() {
  testWidgets('flying photo starts on the tile photo', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();
    final from = rig.tilePhoto;

    await rig.open();

    expect(find.byKey(_flying), findsOneWidget);
    _expectRect(tester.getRect(find.byKey(_flying)), from);
  });

  testWidgets('flying photo ends on the page photo', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();
    final from = rig.tilePhoto;
    final to = rig.photoEnd(const Size(375, 812));

    await rig.open();
    await tester.pump(const Duration(milliseconds: 190));
    final mid = tester.getRect(find.byKey(_flying));
    expect(mid.top, greaterThan(from.top < to.top ? from.top : to.top));
    expect(mid, isNot(from));
    expect(mid, isNot(to));

    await tester.pumpAndSettle();
    expect(find.byKey(_flying), findsNothing);
    _expectRect(tester.getRect(find.byKey(PlantScreen.photoKey)), to);
    final photo = tester.widget<Visibility>(
      find
          .ancestor(
            of: find.byKey(PlantScreen.photoKey),
            matching: find.byType(Visibility),
          )
          .first,
    );
    expect(photo.visible, isTrue);
  });

  testWidgets('source tile hidden during flight and shown after', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump();
    expect(rig.tileShown, isTrue);

    await rig.open();
    await tester.pump(const Duration(milliseconds: 50));
    expect(rig.tileShown, isFalse);

    await tester.pumpAndSettle();
    expect(rig.tileShown, isTrue);

    // Back: hidden while the card flies home, shown once it lands.
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(_flying), findsOneWidget);
    expect(rig.tileShown, isFalse);

    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsNothing);
    expect(rig.tileShown, isTrue);
  });

  for (final width in [375.0, 430.0]) {
    testWidgets('photoRectFor matches the laid-out photo at $width pt', (
      tester,
    ) async {
      final rig = _Rig(tester);
      final size = Size(width, 900);
      await rig.pump(size: size, openPlant: true);

      _expectRect(
        tester.getRect(find.byKey(PlantScreen.photoKey)),
        PlantScreen.photoRectFor(size, _insets),
      );
    });
  }

  testWidgets('reduced motion fades without clip', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(reduceMotion: true);

    await rig.open();
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byKey(_flying), findsNothing);
    expect(
      tester.getRect(find.byKey(_card)),
      Offset.zero & const Size(375, 812),
    );
    final clip = tester.widget<ClipRRect>(find.byKey(_card));
    expect(clip.clipBehavior, Clip.none);
    final fade = tester.widget<Opacity>(
      find
          .ancestor(of: find.byKey(_card), matching: find.byType(Opacity))
          .first,
    );
    expect(fade.opacity, greaterThan(0));
    expect(fade.opacity, lessThan(1));

    // A 150 ms fade: done well before the morph's 380 ms.
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester
          .widget<Opacity>(
            find
                .ancestor(of: find.byKey(_card), matching: find.byType(Opacity))
                .first,
          )
          .opacity,
      1,
    );
    expect(rig.tileShown, isTrue);
  });

  testWidgets('no origin fades', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();

    rig.router.push(myPlantPath(monsteraId));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byKey(_flying), findsNothing);
    final clip = tester.widget<ClipRRect>(find.byKey(_card));
    expect(clip.clipBehavior, Clip.none);
    final fade = tester.widget<Opacity>(
      find
          .ancestor(of: find.byKey(_card), matching: find.byType(Opacity))
          .first,
    );
    expect(fade.opacity, greaterThan(0));
    expect(fade.opacity, lessThan(1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester
          .widget<Opacity>(
            find
                .ancestor(of: find.byKey(_card), matching: find.byType(Opacity))
                .first,
          )
          .opacity,
      1,
    );
  });

  testWidgets('a foreign extra means no origin', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();

    rig.router.push(myPlantPath(monsteraId), extra: 'not an origin');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byKey(_flying), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsOneWidget);
  });

  testWidgets('drag down 150 px pops; 60 px springs back', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();
    await rig.open();
    await tester.pumpAndSettle();

    // 60 px, slowly: the card follows, then springs back to full screen.
    await tester.timedDrag(
      find.byKey(PlantScreen.photoKey),
      const Offset(0, 60),
      const Duration(milliseconds: 600),
    );
    await tester.pump();
    expect(tester.getRect(find.byKey(_card)).top, greaterThan(0));
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsOneWidget);
    expect(
      tester.getRect(find.byKey(_card)),
      Offset.zero & const Size(375, 812),
    );
    expect(rig.tileShown, isTrue);

    // 150 px: past the 120 px line, so it closes.
    await tester.timedDrag(
      find.byKey(PlantScreen.photoKey),
      const Offset(0, 150),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsNothing);
    expect(rig.tileShown, isTrue);
  });

  testWidgets('a fast flick down pops even when short', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();
    await rig.open();
    await tester.pumpAndSettle();

    await tester.fling(
      find.byKey(PlantScreen.photoKey),
      const Offset(0, 80),
      1500,
    );
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsNothing);
  });

  testWidgets('dragging up scrolls the page, never closes it', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();
    await rig.open();
    await tester.pumpAndSettle();

    await tester.timedDrag(
      find.byKey(PlantScreen.photoKey),
      const Offset(0, -200),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsOneWidget);
    expect(
      tester.getRect(find.byKey(_card)),
      Offset.zero & const Size(375, 812),
    );
    expect(
      tester.getRect(find.byKey(PlantScreen.photoKey)).top,
      lessThan(rig.photoEnd(const Size(375, 812)).top),
    );
  });

  testWidgets('a page with nothing under it does not drag', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(openPlant: true);

    await tester.timedDrag(
      find.byKey(PlantScreen.photoKey),
      const Offset(0, 150),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsOneWidget);
    expect(
      tester.getRect(find.byKey(_card)),
      Offset.zero & const Size(375, 812),
    );
  });

  testWidgets('from a scrolled page the photo flies home from where it is', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump();
    await rig.open();
    await tester.pumpAndSettle();
    final list = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(PlantScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    list.position.jumpTo(400);
    await tester.pump();

    await tester.tap(find.byTooltip('Back'));
    await tester.pump();

    final at = tester.getRect(find.byKey(_flying));
    final slot = rig.photoEnd(const Size(375, 812));
    expect(at.top, moreOrLessEquals(slot.top - 400, epsilon: 0.5));
    expect(at.left, moreOrLessEquals(slot.left, epsilon: 0.5));
    await tester.pumpAndSettle();
    expect(find.byType(PlantScreen), findsNothing);
  });

  testWidgets('opening the plant again while it flies home keeps the tile '
      'hidden under the new card', (tester) async {
    final rig = _Rig(tester);
    await rig.pump();
    await rig.open();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    PlantTile.open(tester.element(find.byType(MyPlantsScreen)), monsteraId);
    await tester.pump();
    await tester.pump();
    // The first card lands (300 ms) while the second is still flying.
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(PlantScreen), findsOneWidget);
    expect(rig.tileShown, isFalse);

    await tester.pumpAndSettle();
    expect(rig.tileShown, isTrue);
  });
}
