// Pumps an events widget on the phones it has to fit: 320 and 393 wide, text
// at 1x and 2x, light and dark. Real fonts, so wrapping and clipping are the
// ones a phone shows.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';

typedef TestPhone = ({double width, double scale, Brightness brightness});

final testPhones = <TestPhone>[
  for (final width in [320.0, 393.0])
    for (final scale in [1.0, 2.0])
      for (final brightness in Brightness.values)
        (width: width, scale: scale, brightness: brightness),
];

const smallLargeText = (width: 320.0, scale: 2.0, brightness: Brightness.light);
const usualPhone = (width: 393.0, scale: 1.0, brightness: Brightness.light);

String phoneName(TestPhone phone) =>
    '${phone.width.round()} wide, ${phone.scale}x, ${phone.brightness.name}';

/// Call from `setUpAll`.
Future<void> loadAppFonts() async {
  const families = {
    'BricolageGrotesque': ['BricolageGrotesque-SemiBold'],
    'AtkinsonHyperlegibleNext': [
      'AtkinsonHyperlegibleNext-Regular',
      'AtkinsonHyperlegibleNext-Medium',
      'AtkinsonHyperlegibleNext-SemiBold',
    ],
    'AtkinsonHyperlegibleMono': ['AtkinsonHyperlegibleMono-Regular'],
  };
  for (final MapEntry(:key, :value) in families.entries) {
    final loader = FontLoader(key);
    for (final file in value) {
      final bytes = File('assets/fonts/$file.ttf').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }
}

/// [child] on [phone], in a page 16 from each side that scrolls.
Future<void> pumpOnPhone(
  WidgetTester tester,
  TestPhone phone,
  Widget child, {
  double height = 852,
}) async {
  tester.view.physicalSize = Size(phone.width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(phone.brightness, AppDensity.cozy),
      builder: (context, app) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(phone.scale)),
        child: app ?? const SizedBox.shrink(),
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      ),
    ),
  );
}

/// Tap targets, their labels and text contrast.
///
/// Contrast is read at 2x text only. The guideline takes the text colour from
/// the pixels, and at 1x that can be a blurred letter edge: Linux and macOS
/// disagree. The colours are the same at 2x, and so is the ratio it asks for.
Future<void> expectAccessible(WidgetTester tester) async {
  final handle = tester.ensureSemantics();
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  final page = tester.element(find.byType(Scaffold).first);
  if (MediaQuery.textScalerOf(page).scale(1) >= 2) {
    await expectLater(tester, meetsGuideline(textContrastGuideline));
  }
  handle.dispose();
}
