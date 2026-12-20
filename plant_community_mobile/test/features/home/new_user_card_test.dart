import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/home_keys.dart';
import 'package:plant_community_mobile/features/home/widgets/home_skeleton.dart';
import 'package:plant_community_mobile/features/home/widgets/new_user_card.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';

import 'support/home_test_support.dart';

Widget _card({
  ScanAllowance? allowance,
  HomeNav? nav,
  double textScale = 1,
  String? uid = 'u1',
}) => wrapHome(
  const SingleChildScrollView(
    padding: EdgeInsets.all(20),
    child: NewUserCard(),
  ),
  allowance: allowance,
  nav: nav,
  textScale: textScale,
  uid: uid,
);

void main() {
  testWidgets('shows the example photo labelled Example', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card());
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      'assets/images/home_example_plant.jpg',
    );
    expect(find.text('Example'), findsOneWidget);
  });

  testWidgets('Check a sick plant opens the camera', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_card(nav: nav));
    expect(
      find.descendant(
        of: find.byKey(homeCheckPlantKey),
        matching: find.text('Check a sick plant'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(homeCheckPlantKey));
    await tester.pumpAndSettle();
    expect(nav.location, '/camera');
  });

  testWidgets('Just identify a plant opens identify mode', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_card(nav: nav));
    await tester.tap(find.byKey(homeJustIdentifyKey));
    await tester.pumpAndSettle();
    expect(nav.location, '/camera?mode=identify');
  });

  testWidgets('shows the allowance line when signed in', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card(allowance: allowanceOf()));
    await tester.pump();
    expect(find.text('1 check left today'), findsOneWidget);
  });

  testWidgets('photo has a semantics label', (tester) async {
    setPhone(tester);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_card());
    expect(
      find.bySemanticsLabel('Example: a Monstera in a living room'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('holds at 375 wide and text scale 1.5', (tester) async {
    setPhone(tester, width: 375, height: 812);
    await tester.pumpWidget(
      _card(allowance: allowanceOf(remaining: 0), textScale: 1.5),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final key in [homeCheckPlantKey, homeJustIdentifyKey]) {
      expect(tester.getSize(find.byKey(key)).height, greaterThanOrEqualTo(44));
    }
  });

  testWidgets('skeleton has no spinner and no text', (tester) async {
    setPhone(tester);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      wrapHome(
        const SingleChildScrollView(
          padding: EdgeInsets.all(20),
          child: HomeSkeleton(),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(Text), findsNothing);
    expect(find.bySemanticsLabel('Loading your plants'), findsOneWidget);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });
}
