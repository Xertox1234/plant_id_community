import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/event_facts.dart';
import 'package:plant_community_mobile/features/events/widgets/event_parts.dart';
import 'package:plant_community_mobile/features/events/widgets/event_sheets.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_buttons.dart';
import 'package:plant_community_mobile/features/forum/widgets/author_identity.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_notice.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_surfaces.dart';

import '../support/phone_matrix.dart';

const _first = SizedBox(key: ValueKey('first'), height: 10);
const _second = SizedBox(key: ValueKey('second'), height: 10);

bool _sideBySide(WidgetTester tester) =>
    tester.getTopLeft(find.byKey(const ValueKey('first'))).dy ==
    tester.getTopLeft(find.byKey(const ValueKey('second'))).dy;

/// No label under [finder] is cut off with an ellipsis.
void _expectWhole(WidgetTester tester, String label) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: find.text(label), matching: find.byType(RichText)),
  );
  expect(paragraph.didExceedMaxLines, isFalse, reason: '"$label" is cut off');
}

/// Every part, built as a screen would.
final _parts = <String, Widget Function()>{
  'Pair': () => const Pair(
    first: Text('Starts 9:00 AM'),
    second: Text('Ends 3:00 PM'),
    need: 260,
  ),
  'Line': () => const Line(
    icon: LucideIcons.mapPin,
    text: 'Calgary, AB · Riverside Community Hall',
  ),
  'Two': () => Two(
    first: 'In person',
    second: 'Online',
    isFirst: true,
    onChanged: (_) {},
  ),
  'Pill': () => Wrap(
    spacing: 8,
    children: [
      Pill(label: 'All cities', drop: true, onTap: () {}),
      Pill(label: 'Farmers market', on: true, onTap: () {}),
    ],
  ),
  'RowBox': () => RowBox(
    icon: LucideIcons.messagesSquare,
    title: 'Talk about it in the forum',
    subtitle: 'Local meetups, 2 replies',
    trail: LucideIcons.chevronRight,
    onTap: () {},
  ),
  'RowBox with no action': () => const RowBox(
    icon: LucideIcons.clock,
    title: 'Thread awaiting approval',
    subtitle: 'A moderator checks it first. Only you see this.',
  ),
  'Trouble': () => Trouble(
    icon: LucideIcons.calendarX2,
    title: 'This date is cancelled',
    lines: const [
      'Hall closed for New Year',
      'The next one is on Saturday, January 9.',
    ],
    action: 'Put it back on',
    onAction: () {},
  ),
  'Trouble with two actions': () => Trouble(
    icon: null,
    title: 'Your event is live',
    lines: const [
      'The photo wasn’t added. The server couldn’t use that photo.',
    ],
    action: 'Choose another',
    onAction: () {},
    other: 'Skip the photo',
    onOther: () {},
  ),
  'Face': () => const Row(
    children: [
      Face(username: 'riverside_market'),
      SizedBox(width: 6),
      Text('riverside_market'),
    ],
  ),
  'EventCover': () => const EventCover(
    url: null,
    categorySlug: 'farmers-market',
    height: 193,
    radius: 22,
  ),
  'ReplyButtons': () => ReplyButtons(reply: null, onReply: (_) {}),
  'ReplyButtons, attending': () =>
      ReplyButtons(reply: Reply.attending, onReply: (_) {}),
  'ReplyButtons, not attending': () =>
      ReplyButtons(reply: Reply.notAttending, onReply: (_) {}),
  'EventDateFact': () => const EventDateFact(
    month: 'Dec',
    dayOfMonth: '26',
    title: 'Saturday, December 26',
    time: '9:00 AM to 3:00 PM',
    repeat: 'Every Saturday until Apr 24, 2027',
  ),
  'EventPlaceFact': () => const EventPlaceFact(
    online: false,
    title: 'Riverside Community Hall',
    lines: ['1180 Bow Trail, Calgary, AB'],
  ),
  'EventPlaceFact, online': () => EventPlaceFact(
    online: true,
    title: 'Online',
    linkText: 'Open the join link',
    onLink: () {},
  ),
  'EventHostNote': () => const EventHostNote('From the host: Indoors today'),
  'PickRow': () => Column(
    children: [
      PickRow(
        title: 'Only Sat, Dec 26',
        subtitle: 'Its time, or a short note',
        selected: true,
        onTap: () {},
      ),
      PickRow(title: 'All upcoming dates', selected: false, onTap: () {}),
    ],
  ),
  'EventSheet': () => EventSheet(
    title: 'Put Riverside Farmers Market back on?',
    confirm: 'Put it back on',
    back: 'Keep it off',
    error: 'Check your connection and try again.',
    onConfirm: () {},
    children: const [Text('Its upcoming dates return.')],
  ),
  'EventSheet, danger': () => EventSheet(
    title: 'Cancel Riverside Farmers Market?',
    confirm: 'Cancel event',
    back: 'Keep event',
    danger: true,
    onConfirm: () {},
    children: const [Text('All 17 upcoming dates are cancelled.')],
  ),
};

/// A page with one button that opens a sheet whose [busy] the test can change.
Future<ValueNotifier<bool>> _openSheet(
  WidgetTester tester, {
  required bool busy,
  TestPhone phone = usualPhone,
  double height = 852,
  String title = 'Report this event',
  String? confirm = 'Send report',
  String? back = 'Back',
  List<Widget> children = const [TextField()],
}) async {
  final notifier = ValueNotifier(busy);
  addTearDown(notifier.dispose);
  await pumpOnPhone(
    tester,
    phone,
    height: height,
    Builder(
      builder: (context) => TextButton(
        onPressed: () => showEventSheet<void>(
          context,
          builder: (_) => ValueListenableBuilder<bool>(
            valueListenable: notifier,
            builder: (_, value, _) => EventSheet(
              title: title,
              confirm: confirm,
              back: back,
              busy: value,
              onConfirm: () {},
              children: children,
            ),
          ),
        ),
        child: const Text('Open'),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await _settle(tester);
  return notifier;
}

/// Bounded: a busy sheet's spinner never comes to rest.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  setUpAll(loadAppFonts);

  for (final MapEntry(key: name, value: build) in _parts.entries) {
    group(name, () {
      for (final phone in testPhones) {
        testWidgets('fits ${phoneName(phone)}', (tester) async {
          await pumpOnPhone(tester, phone, build());
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull);
          await expectAccessible(tester);
        });
      }
    });
  }

  testWidgets('pair_stacks_at_large_text', (tester) async {
    const pair = Pair(first: _first, second: _second, need: 260);
    // 361 wide of the 393: 361 at 1x, 180 at 2x.
    await pumpOnPhone(tester, usualPhone, pair);
    expect(_sideBySide(tester), isTrue);
    await pumpOnPhone(tester, (
      width: 393,
      scale: 2,
      brightness: Brightness.light,
    ), pair);
    await tester.pumpAndSettle();
    expect(_sideBySide(tester), isFalse);
  });

  testWidgets('a_pair_shares_the_width_as_asked', (tester) async {
    await pumpOnPhone(
      tester,
      usualPhone,
      const Pair(
        first: _first,
        second: _second,
        need: 260,
        firstFlex: 3,
        secondFlex: 2,
        gapWidth: 11,
      ),
    );
    // 361 less the gap, in fifths.
    expect(tester.getSize(find.byKey(const ValueKey('first'))).width, 210);
    expect(tester.getSize(find.byKey(const ValueKey('second'))).width, 140);
  });

  group('cover', () {
    const icons = {
      'farmers-market': LucideIcons.shoppingBasket,
      'market': LucideIcons.tag,
      'store-promo': LucideIcons.store,
      'other': LucideIcons.sprout,
      'a-category-added-later': LucideIcons.sprout,
    };
    for (final MapEntry(key: slug, value: icon) in icons.entries) {
      testWidgets('cover_without_photo_shows_the_category: $slug', (
        tester,
      ) async {
        await pumpOnPhone(
          tester,
          usualPhone,
          EventCover(url: null, categorySlug: slug, height: 120),
        );
        expect(find.byIcon(icon), findsOneWidget);
        expect(find.byType(CachedNetworkImage), findsNothing);
      });
    }

    testWidgets('an_empty_address_is_no_photo', (tester) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        const EventCover(url: '', categorySlug: 'market', height: 120),
      );
      expect(find.byType(CachedNetworkImage), findsNothing);
      expect(find.byIcon(LucideIcons.tag), findsOneWidget);
    });

    for (final url in [null, 'https://example.test/cover.jpg']) {
      testWidgets('is_hidden_from_screen_readers: ${url ?? 'no photo'}', (
        tester,
      ) async {
        await pumpOnPhone(
          tester,
          usualPhone,
          EventCover(url: url, categorySlug: 'market', height: 120),
        );
        // Around the whole picture, whatever it holds.
        final around = find.descendant(
          of: find.byType(EventCover),
          matching: find.ancestor(
            of: find.byType(ClipRRect),
            matching: find.byType(ExcludeSemantics),
          ),
        );
        expect(around, findsOneWidget);
        expect(tester.widget<ExcludeSemantics>(around).excluding, isTrue);
      });
    }

    testWidgets('a_photo_that_fails_to_load_shows_the_category', (
      tester,
    ) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        const EventCover(
          url: 'https://example.test/cover.jpg',
          categorySlug: 'market',
          height: 120,
        ),
      );
      final finder = find.byType(CachedNetworkImage);
      final image = tester.widget<CachedNetworkImage>(finder);
      expect(image.imageUrl, 'https://example.test/cover.jpg');
      final failed = image.errorWidget;
      expect(failed, isNotNull);
      if (failed == null) return;
      final fallback = failed(tester.element(finder), image.imageUrl, 'no');
      await pumpOnPhone(tester, usualPhone, fallback);
      expect(find.byIcon(LucideIcons.tag), findsOneWidget);
    });

    testWidgets('takes_the_size_asked_for_and_dims_when_muted', (tester) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        const Align(
          child: EventCover(
            url: null,
            categorySlug: 'market',
            width: 84,
            height: 84,
            radius: 10,
            muted: true,
            iconSize: 30,
          ),
        ),
      );
      expect(tester.getSize(find.byType(EventCover)), const Size(84, 84));
      expect(tester.widget<Icon>(find.byType(Icon)).size, 30);
      expect(
        tester.widget<Opacity>(find.byType(Opacity)).opacity,
        closeTo(0.45, 0.001),
      );
    });
  });

  group('reply buttons', () {
    testWidgets('reply_buttons_are_48_high_and_say_which_is_selected', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpOnPhone(
        tester,
        usualPhone,
        ReplyButtons(reply: Reply.attending, onReply: (_) {}),
      );
      for (final label in ['Attending', 'Not attending']) {
        final node = tester.getSemantics(find.bySemanticsLabel(label));
        expect(node.rect.height, greaterThanOrEqualTo(48), reason: label);
        expect(node.childrenCount, 0, reason: label);
        expect(
          node,
          isSemantics(
            label: label,
            isButton: true,
            isEnabled: true,
            hasTapAction: true,
            isSelected: label == 'Attending',
          ),
        );
      }
      expect(find.byIcon(LucideIcons.check), findsOneWidget);
      expect(find.byIcon(LucideIcons.x), findsNothing);
      handle.dispose();
    });

    testWidgets('each_press_says_which_was_pressed_selected_or_not', (
      tester,
    ) async {
      final pressed = <Reply>[];
      await pumpOnPhone(
        tester,
        usualPhone,
        ReplyButtons(reply: Reply.notAttending, onReply: pressed.add),
      );
      await tester.tap(find.text('Attending'));
      await tester.tap(find.text('Not attending'));
      expect(pressed, [Reply.attending, Reply.notAttending]);
      expect(find.byIcon(LucideIcons.x), findsOneWidget);
    });

    testWidgets('busy_takes_no_presses', (tester) async {
      final handle = tester.ensureSemantics();
      final pressed = <Reply>[];
      await pumpOnPhone(
        tester,
        usualPhone,
        ReplyButtons(reply: null, onReply: pressed.add, busy: true),
      );
      await tester.tap(find.text('Attending'), warnIfMissed: false);
      expect(pressed, isEmpty);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Attending')),
        isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
      );
      handle.dispose();
    });
  });

  group('reply buttons on a narrow phone', () {
    for (final reply in [null, ...Reply.values]) {
      testWidgets('keep each label on one line at 320: $reply', (tester) async {
        await pumpOnPhone(
          tester,
          (width: 320, scale: 1, brightness: Brightness.light),
          CanopyCard(
            padding: const EdgeInsets.all(16),
            child: ReplyButtons(reply: reply, onReply: (_) {}),
          ),
        );
        final tops = <double>{};
        for (final label in ['Attending', 'Not attending']) {
          final text = find.text(label);
          expect(tester.getSize(text).height, lessThan(30), reason: label);
          tops.add(tester.getTopLeft(text).dy);
        }
        // Side by side, chosen or not.
        expect(tops, hasLength(1));
      });
    }

    testWidgets('are_equal_where_there_is_room', (tester) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        ReplyButtons(reply: Reply.notAttending, onReply: (_) {}),
      );
      final widths = tester
          .widgetList<InkWell>(find.byType(InkWell))
          .map((w) => tester.getSize(find.byWidget(w)).width)
          .toSet();
      expect(widths, hasLength(1));
    });
  });

  testWidgets('pills_and_halves_are_toggles_that_report_their_press', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final chosen = <bool>[];
    var pressed = 0;
    await pumpOnPhone(
      tester,
      usualPhone,
      Column(
        children: [
          Two(
            first: 'Upcoming',
            second: 'Past',
            isFirst: true,
            onChanged: chosen.add,
          ),
          Pill(label: 'Hosting', on: true, onTap: () => pressed++),
        ],
      ),
    );
    await tester.tap(find.text('Past'));
    await tester.tap(find.text('Upcoming'));
    await tester.tap(find.text('Hosting'));
    expect(chosen, [false, true]);
    expect(pressed, 1);
    for (final (label, selected) in [
      ('Upcoming', true),
      ('Past', false),
      ('Hosting', true),
    ]) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.rect.height, greaterThanOrEqualTo(48), reason: label);
      expect(node, isSemantics(isButton: true, isSelected: selected));
    }
    handle.dispose();
  });

  testWidgets('a_face_is_the_forum_avatar_and_says_nothing', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpOnPhone(tester, usualPhone, const Face(username: 'pothos_pete'));
    expect(find.byType(AuthorAvatar), findsOneWidget);
    expect(tester.getSize(find.byType(AuthorAvatar)), const Size(24, 24));
    expect(find.semantics.byLabel('P'), findsNothing);
    handle.dispose();
  });

  testWidgets('the_join_link_is_a_48_high_link', (tester) async {
    final handle = tester.ensureSemantics();
    var opened = 0;
    await pumpOnPhone(
      tester,
      usualPhone,
      EventPlaceFact(
        online: true,
        title: 'Online',
        linkText: 'Open the join link',
        onLink: () => opened++,
      ),
    );
    await tester.tap(find.text('Open the join link'));
    expect(opened, 1);
    expect(find.byIcon(LucideIcons.video), findsOneWidget);
    final node = tester.getSemantics(
      find.bySemanticsLabel('Online\nOpen the join link'),
    );
    expect(node.rect.height, greaterThanOrEqualTo(48));
    expect(node, isSemantics(isLink: true, hasTapAction: true));
    handle.dispose();
  });

  testWidgets('the_date_tile_is_not_read_twice', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpOnPhone(
      tester,
      usualPhone,
      const EventDateFact(
        month: 'Dec',
        dayOfMonth: '26',
        title: 'Saturday, December 26',
        time: '9:00 AM to 3:00 PM',
      ),
    );
    expect(find.text('26'), findsOneWidget);
    expect(find.semantics.byLabel(RegExp(r'^26$')), findsNothing);
    expect(find.byIcon(LucideIcons.repeat), findsNothing);
    handle.dispose();
  });

  testWidgets('long_button_labels_stay_whole_at_320_and_200_percent', (
    tester,
  ) async {
    for (final label in [
      'Put it back on',
      'Choose another',
      'Clear filters',
      'Skip the photo',
    ]) {
      await pumpOnPhone(
        tester,
        smallLargeText,
        Trouble(
          icon: LucideIcons.calendarX2,
          title: 'This date is cancelled',
          action: label,
          onAction: () {},
        ),
      );
      _expectWhole(tester, label);
    }
    for (final label in ['Put it back on', 'Create thread', 'Keep editing']) {
      await pumpOnPhone(
        tester,
        smallLargeText,
        EventSheet(
          title: 'Sheet',
          confirm: label,
          back: 'Keep it off',
          onConfirm: () {},
          children: const [],
        ),
      );
      _expectWhole(tester, label);
    }
  });

  group('sheet', () {
    testWidgets('a_busy_sheet_ignores_outside_taps', (tester) async {
      await _openSheet(tester, busy: true);
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      expect(find.byType(EventSheet), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('a_busy_sheet_ignores_drags_and_the_system_back', (
      tester,
    ) async {
      await _openSheet(tester, busy: true);
      // On the handle, the title and the field.
      final sheet = tester.getTopLeft(find.byType(EventSheet));
      for (final from in [
        sheet + const Offset(196, 12),
        tester.getCenter(find.text('Report this event')),
        tester.getCenter(find.byType(TextField)),
      ]) {
        await tester.flingFrom(from, const Offset(0, 500), 2000);
        await _settle(tester);
        expect(find.byType(EventSheet), findsOneWidget, reason: '$from');
        expect(tester.getTopLeft(find.byType(EventSheet)), sheet);
      }
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(EventSheet), findsOneWidget);
      await tester.tap(find.text('Back'), warnIfMissed: false);
      await _settle(tester);
      expect(find.byType(EventSheet), findsOneWidget);
    });

    testWidgets('an_idle_sheet_closes_every_way', (tester) async {
      Future<void> closes(Future<void> Function() close) async {
        await _openSheet(tester, busy: false);
        await close();
        await _settle(tester);
        expect(find.byType(EventSheet), findsNothing);
      }

      await closes(() => tester.tapAt(const Offset(10, 10)));
      await closes(
        () => tester.flingFrom(
          tester.getCenter(find.text('Report this event')),
          const Offset(0, 500),
          2000,
        ),
      );
      await closes(tester.binding.handlePopRoute);
      await closes(() => tester.tap(find.text('Back')));
    });

    testWidgets('what_was_typed_survives_going_busy', (tester) async {
      final busy = await _openSheet(tester, busy: false);
      await tester.enterText(find.byType(TextField), 'Wrong day');
      busy.value = true;
      await _settle(tester);
      expect(find.text('Wrong day'), findsOneWidget);
    });

    for (final (phone, height, keyboard) in [
      (usualPhone, 852.0, 336.0),
      (smallLargeText, 568.0, 300.0),
    ]) {
      testWidgets('stays_above_the_keyboard_and_scrolls: ${phoneName(phone)}', (
        tester,
      ) async {
        await _openSheet(tester, busy: false, phone: phone, height: height);
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await _settle(tester);
        expect(tester.takeException(), isNull);
        // There is still somewhere to tap outside it.
        expect(
          tester.getTopLeft(find.byType(EventSheet)).dy,
          greaterThanOrEqualTo(48),
        );
        await tester.ensureVisible(find.text('Back'));
        await _settle(tester);
        expect(
          tester.getBottomLeft(find.text('Back')).dy,
          lessThan(height - keyboard),
        );
        await tester.tapAt(const Offset(160, 10));
        await _settle(tester);
        expect(find.byType(EventSheet), findsNothing);
      });
    }

    group('long, on a small phone', () {
      final chosen = <int>[];
      final rows = [
        for (var i = 1; i <= 12; i++)
          PickRow(
            title: 'City $i',
            selected: i == 1,
            onTap: () => chosen.add(i),
          ),
      ];
      Future<void> open(
        WidgetTester tester, {
        required double scale,
        bool busy = false,
      }) => _openSheet(
        tester,
        busy: busy,
        phone: (width: 320, scale: scale, brightness: Brightness.light),
        height: 568,
        title: 'City',
        confirm: busy ? 'Save' : null,
        back: null,
        children: rows,
      );
      Offset top(WidgetTester tester) =>
          tester.getTopLeft(find.byType(EventSheet));

      for (final scale in [1.0, 2.0]) {
        testWidgets('leaves_the_scrim_and_reaches_its_last_row: ${scale}x', (
          tester,
        ) async {
          chosen.clear();
          await open(tester, scale: scale);
          expect(top(tester).dy, greaterThanOrEqualTo(48));
          await tester.ensureVisible(find.text('City 12'));
          await _settle(tester);
          await tester.tap(find.text('City 12'));
          expect(chosen, [12]);
          await tester.tapAt(const Offset(160, 10));
          await _settle(tester);
          expect(find.byType(EventSheet), findsNothing);
        });

        testWidgets('closes_by_its_handle: ${scale}x', (tester) async {
          await open(tester, scale: scale);
          await tester.flingFrom(
            top(tester) + const Offset(160, 12),
            const Offset(0, 400),
            2000,
          );
          await _settle(tester);
          expect(find.byType(EventSheet), findsNothing);
        });
      }

      testWidgets('closes_by_its_title', (tester) async {
        await open(tester, scale: 1);
        await tester.flingFrom(
          tester.getCenter(find.text('City')),
          const Offset(0, 400),
          2000,
        );
        await _settle(tester);
        expect(find.byType(EventSheet), findsNothing);
      });

      testWidgets('with_large_text_the_handle_alone_is_48_to_drag', (
        tester,
      ) async {
        await open(tester, scale: 2);
        await tester.flingFrom(
          top(tester) + const Offset(20, 44),
          const Offset(0, 400),
          2000,
        );
        await _settle(tester);
        expect(find.byType(EventSheet), findsNothing);
      });

      testWidgets('holds_its_handle_while_busy', (tester) async {
        await open(tester, scale: 1, busy: true);
        final before = top(tester);
        await tester.flingFrom(
          before + const Offset(160, 12),
          const Offset(0, 400),
          2000,
        );
        await _settle(tester);
        expect(top(tester), before);
      });
    });

    for (final danger in [false, true]) {
      final kind = danger ? 'danger' : 'plain';
      EventSheet sheet({
        VoidCallback? onConfirm,
        VoidCallback? onBack,
        bool busy = false,
      }) => EventSheet(
        title: 'Cancel?',
        confirm: 'Yes',
        back: 'No',
        danger: danger,
        busy: busy,
        onConfirm: onConfirm,
        onBack: onBack,
        children: const [],
      );

      testWidgets('its_buttons_call_back: $kind', (tester) async {
        var confirmed = 0;
        var declined = 0;
        await pumpOnPhone(
          tester,
          usualPhone,
          sheet(onConfirm: () => confirmed++, onBack: () => declined++),
        );
        await tester.tap(find.text('Yes'));
        await tester.tap(find.text('No'));
        expect((confirmed, declined), (1, 1));
      });

      testWidgets('confirm_is_off_without_a_callback: $kind', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpOnPhone(tester, usualPhone, sheet());
        expect(
          tester.getSemantics(find.text('Yes')),
          isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
        );
        handle.dispose();
      });

      testWidgets('busy_takes_no_press_and_says_so: $kind', (tester) async {
        final handle = tester.ensureSemantics();
        var confirmed = 0;
        await pumpOnPhone(
          tester,
          usualPhone,
          sheet(onConfirm: () => confirmed++, busy: true),
        );
        await tester.tap(find.text('Yes'), warnIfMissed: false);
        expect(confirmed, 0);
        final node = tester.getSemantics(find.text('Yes'));
        expect(node, isSemantics(isEnabled: false));
        expect(node.label, contains('In progress'));
        handle.dispose();
      });
    }

    test('busy_needs_a_confirm_button_to_show_it', () {
      expect(
        () => EventSheet(
          title: 'City',
          confirm: null,
          back: null,
          busy: true,
          children: const [],
        ),
        throwsAssertionError,
      );
    });

    testWidgets('a_choice_that_cannot_be_made_says_so', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpOnPhone(
        tester,
        usualPhone,
        Column(
          children: [
            PickRow(title: 'Open', selected: false, onTap: () {}),
            const PickRow(title: 'Closed', selected: false, onTap: null),
          ],
        ),
      );
      for (final (label, enabled) in [('Open', true), ('Closed', false)]) {
        expect(
          tester.getSemantics(find.bySemanticsLabel(label)),
          isSemantics(isEnabled: enabled, hasTapAction: enabled),
        );
        final faded = find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (w) => w is Opacity && w.opacity == 0.5,
          ),
        );
        expect(faded, enabled ? findsNothing : findsOneWidget);
      }
      handle.dispose();
    });

    testWidgets('announces_its_error', (tester) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        EventSheet(
          title: 'Report this event',
          confirm: 'Send report',
          back: 'Back',
          error: 'Check your connection and try again.',
          onConfirm: () {},
          children: const [],
        ),
      );
      final notice = tester.widget<CanopyNotice>(find.byType(CanopyNotice));
      expect(notice.message, 'Check your connection and try again.');
      expect(notice.tone, CanopyNoticeTone.error);
      expect(notice.liveRegion, isTrue);
    });

    testWidgets('a_sheet_with_no_buttons_is_only_its_choices', (tester) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        const EventSheet(
          title: 'City',
          confirm: null,
          back: null,
          children: [Text('All cities')],
        ),
      );
      expect(find.byType(InkWell), findsNothing);
    });
  });

  testWidgets('trouble_can_have_a_second_action', (tester) async {
    final pressed = <String>[];
    await pumpOnPhone(
      tester,
      usualPhone,
      Trouble(
        icon: null,
        title: 'Your event is live',
        action: 'Try again',
        onAction: () => pressed.add('again'),
        other: 'Skip the photo',
        onOther: () => pressed.add('skip'),
      ),
    );
    await tester.tap(find.text('Skip the photo'));
    await tester.tap(find.text('Try again'));
    expect(pressed, ['skip', 'again']);
  });

  testWidgets('trouble_is_announced_and_its_action_works', (tester) async {
    final handle = tester.ensureSemantics();
    var tried = 0;
    await pumpOnPhone(
      tester,
      usualPhone,
      Trouble(
        icon: null,
        title: 'Events didn’t load',
        lines: const ['Check your connection and try again.'],
        action: 'Try again',
        onAction: () => tried++,
      ),
    );
    expect(
      tester.getSemantics(find.text('Events didn’t load')),
      isSemantics(
        isLiveRegion: true,
        label: 'Events didn’t load\nCheck your connection and try again.',
      ),
    );
    await tester.tap(find.text('Try again'));
    expect(tried, 1);
    handle.dispose();
  });
}
