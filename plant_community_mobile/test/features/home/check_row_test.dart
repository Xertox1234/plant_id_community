import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/home/home_keys.dart';
import 'package:plant_community_mobile/features/home/widgets/check_row.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';

import 'support/home_test_support.dart';

Widget _row({
  ScanAllowance? allowance,
  HomeNav? nav,
  double textScale = 1,
  String? uid = 'u1',
}) => wrapHome(
  Builder(
    builder: (context) => SingleChildScrollView(
      padding: EdgeInsets.all(context.canopy.padScreen),
      child: const CheckRow(),
    ),
  ),
  allowance: allowance,
  nav: nav,
  textScale: textScale,
  uid: uid,
);

void main() {
  testWidgets('the row opens the camera', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_row(nav: nav));
    await tester.pump();
    expect(find.text('Something look off?'), findsOneWidget);
    await tester.tap(find.byKey(homeCheckPlantKey));
    await tester.pumpAndSettle();
    expect(nav.location, '/camera');
  });

  testWidgets('Just identify a plant opens identify mode', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_row(nav: nav));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(homeJustIdentifyKey),
        matching: find.text('Just identify a plant'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(homeJustIdentifyKey));
    await tester.pumpAndSettle();
    expect(nav.location, '/camera?mode=identify');
  });

  testWidgets('the row runs the full width of the page', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_row());
    await tester.pump();
    final pad = tester.element(find.byType(CheckRow)).canopy.padScreen;
    final row = tester.getRect(find.byKey(homeCheckPlantKey));
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(row.left, pad);
    expect(row.right, width - pad);
  });

  testWidgets('one check left', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_row(allowance: allowanceOf()));
    await tester.pump();
    expect(find.text('1 check left today'), findsOneWidget);
  });

  testWidgets('three checks left', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(
      _row(allowance: allowanceOf(isPremium: true, remaining: 3)),
    );
    await tester.pump();
    expect(find.text('3 checks left today'), findsOneWidget);
  });

  testWidgets('none left, free: names the premium limit', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_row(allowance: allowanceOf(remaining: 0)));
    await tester.pump();
    expect(
      find.text('No checks left today · Go premium for 3'),
      findsOneWidget,
    );
  });

  testWidgets('none left, premium: says when more come', (tester) async {
    setPhone(tester);
    final a = allowanceOf(isPremium: true, remaining: 0);
    await tester.pumpWidget(_row(allowance: a));
    await tester.pump();
    expect(find.text('More checks at ${a.resetsAtLabel}'), findsOneWidget);
  });

  testWidgets('no allowance: no allowance text', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_row());
    await tester.pump();
    expect(find.byType(AllowanceLine), findsOneWidget);
    expect(find.textContaining('left today'), findsNothing);
    expect(tester.getSize(find.byType(AllowanceLine)).height, 0);
  });

  testWidgets('targets are at least 44 high; holds at text scale 1.5', (
    tester,
  ) async {
    setPhone(tester, width: 375, height: 812);
    await tester.pumpWidget(
      _row(allowance: allowanceOf(remaining: 0), textScale: 1.5),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final key in [homeCheckPlantKey, homeJustIdentifyKey]) {
      expect(tester.getSize(find.byKey(key)).height, greaterThanOrEqualTo(44));
    }
  });
}
