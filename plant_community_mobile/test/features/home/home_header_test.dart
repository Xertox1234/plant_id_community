import 'package:flutter/semantics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/features/home/widgets/home_header.dart';

import 'support/home_test_support.dart';

void main() {
  testWidgets('shows the date in the label style', (tester) async {
    await tester.pumpWidget(wrapHome(const HomeHeader()));
    expect(find.text('SAT 19 DEC'), findsOneWidget);
  });

  testWidgets('avatar shows the initial and opens Profile', (tester) async {
    final nav = HomeNav();
    await tester.pumpWidget(
      wrapHome(const HomeHeader(), displayName: 'sam', nav: nav),
    );
    expect(find.text('S'), findsOneWidget);
    await tester.tap(find.byKey(HomeHeader.avatarKey));
    await tester.pumpAndSettle();
    expect(nav.location, '/profile');
  });

  testWidgets('a screen reader can activate the avatar', (tester) async {
    final handle = tester.ensureSemantics();
    final nav = HomeNav();
    await tester.pumpWidget(
      wrapHome(const HomeHeader(), displayName: 'sam', nav: nav),
    );
    final node = tester.getSemantics(find.bySemanticsLabel('Profile'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel('Profile'));
    await tester.pumpAndSettle();
    expect(nav.location, '/profile');
    handle.dispose();
  });

  testWidgets('no display name shows a person icon', (tester) async {
    await tester.pumpWidget(wrapHome(const HomeHeader()));
    expect(find.byIcon(LucideIcons.user), findsOneWidget);
  });

  testWidgets('signed out shows Sign in and opens login', (tester) async {
    final nav = HomeNav();
    await tester.pumpWidget(wrapHome(const HomeHeader(), uid: null, nav: nav));
    expect(find.byKey(HomeHeader.avatarKey), findsNothing);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(nav.location, '/login');
  });

  testWidgets('date changes after midnight while signed out', (tester) async {
    var clock = DateTime(2026, 12, 19, 23, 59, 30);
    await tester.pumpWidget(
      wrapHome(const HomeHeader(), uid: null, now: () => clock),
    );
    expect(find.text('SAT 19 DEC'), findsOneWidget);
    clock = clock.add(const Duration(seconds: 31));
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('SUN 20 DEC'), findsOneWidget);
  });

  testWidgets('date changes when the app resumes on a new day', (tester) async {
    var clock = DateTime(2026, 12, 19, 12);
    await tester.pumpWidget(wrapHome(const HomeHeader(), now: () => clock));
    clock = DateTime(2026, 12, 21, 9);
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(find.text('MON 21 DEC'), findsOneWidget);
  });

  testWidgets('avatar tap target is at least 44', (tester) async {
    await tester.pumpWidget(wrapHome(const HomeHeader()));
    final size = tester.getSize(find.byKey(HomeHeader.avatarKey));
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
  });
}
