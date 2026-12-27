import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/utils/board_identity.dart';
import 'package:plant_community_mobile/features/forum/widgets/home/forum_activity_card.dart';
import 'package:plant_community_mobile/features/forum/widgets/home/forum_latest_replies_view.dart';
import 'package:plant_community_mobile/features/forum/widgets/topic_card.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_accents.dart';

import '../../home/support/home_test_support.dart' show contrast;
import '../support/forum_test_support.dart';

/// One board per tone.
const _boards = {
  CanopyTone.sage: ('plant-identification', 'Identification'),
  CanopyTone.pollen: ('care-problems', 'Care'),
  CanopyTone.bloom: ('pests-diseases', 'Pests'),
  CanopyTone.orchid: ('garden-design', 'Design'),
};

Future<void> _pump(
  WidgetTester tester,
  Brightness brightness,
  Widget child, {
  FakeForumApi? api,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        forumApiProvider.overrideWithValue(api ?? FakeForumApi()),
        authServiceProvider.overrideWith(
          () => FakeAuthService(loggedIn: false),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.build(brightness, AppTheme.defaultDensity),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// [text] and the icon beside it read at 4.5:1 with [tints] laid over every
/// stop of a card, plain and under the brightest of its sweep.
void _expectReadable(
  WidgetTester tester,
  String text, {
  IconData? icon,
  List<Color> tints = const [],
}) {
  final canopy = tester.element(find.text(text)).canopy;
  final words = tester.widget<Text>(find.text(text)).style!.color!;
  for (final stop in canopy.gradCard) {
    for (final card in [stop, Color.alphaBlend(canopy.sweep, stop)]) {
      final fill = tints.fold(card, (under, t) => Color.alphaBlend(t, under));
      expect(contrast(words, fill), greaterThanOrEqualTo(4.5), reason: text);
    }
  }
  if (icon != null) {
    expect(tester.widget<Icon>(find.byIcon(icon)).color, words);
  }
}

Color _chipFill(WidgetTester tester, String label) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.widgetWithText(CanopyChip, label),
      matching: find.byType(DecoratedBox),
    ),
  );
  return (box.decoration as BoxDecoration).color!;
}

void main() {
  for (final brightness in Brightness.values) {
    for (final MapEntry(key: tone, value: (slug, label)) in _boards.entries) {
      testWidgets('the ${tone.name} board name reads, ${brightness.name}', (
        tester,
      ) async {
        expect(boardIdentity(slug).tone, tone);
        await _pump(
          tester,
          brightness,
          ForumActivityCard(
            topic: ForumRecentTopic(
              id: 1,
              slug: 't',
              title: 'A topic',
              board: ForumTopicBoardRef(id: 1, slug: slug, title: label),
              replyCount: 2,
              isSolved: true,
            ),
            onOpen: () {},
          ),
        );
        _expectReadable(
          tester,
          label,
          icon: boardIdentity(slug).icon,
          tints: [_chipFill(tester, label)],
        );
        _expectReadable(tester, 'Solved', icon: LucideIcons.circleCheck);
      });
    }

    testWidgets('"Solution" reads, ${brightness.name}', (tester) async {
      final api = FakeForumApi()
        ..latestRepliesByTopic = {
          1: ForumLatestReplies(
            solution: ForumLatestReply(
              id: 1,
              author: author(),
              excerpt: 'It is a hoya.',
            ),
          ),
        };
      await _pump(
        tester,
        brightness,
        ForumLatestRepliesView(topicId: 1, onOpen: () {}),
        api: api,
      );
      _expectReadable(
        tester,
        'Solution',
        tints: [_chipFill(tester, 'Solution')],
      );
    });

    for (final pinned in [true, false]) {
      testWidgets('a ${pinned ? 'pinned' : 'plain'} row\'s labels read, '
          '${brightness.name}', (tester) async {
        await _pump(
          tester,
          brightness,
          TopicRow(
            topic: ForumTopicListItem(
              id: 1,
              title: 'A topic',
              slug: 't',
              author: author(),
              isPinned: pinned,
              isClosed: false,
              locked: true,
              replyCount: 1,
              viewCount: 1,
              isUnread: false,
              isSolved: true,
            ),
          ),
        );
        final wash = [
          if (pinned)
            tester
                .widget<ColoredBox>(
                  find
                      .descendant(
                        of: find.byType(TopicRow),
                        matching: find.byType(ColoredBox),
                      )
                      .first,
                )
                .color,
        ];
        if (pinned) {
          expect(wash.single.a, closeTo(0.10, 0.01));
          _expectReadable(tester, 'Pinned', icon: LucideIcons.pin, tints: wash);
        }
        _expectReadable(tester, 'Locked', icon: LucideIcons.lock, tints: wash);
        _expectReadable(
          tester,
          'Solved',
          icon: LucideIcons.circleCheck,
          tints: wash,
        );
      });
    }
  }
}
