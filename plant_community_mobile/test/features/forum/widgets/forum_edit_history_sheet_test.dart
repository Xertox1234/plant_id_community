import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/widgets/forum_edit_history_sheet.dart';

import '../support/forum_test_support.dart';

/// Holds each revision-detail fetch until the test completes its gate.
class _GatedRevisionApi extends FakeForumApi {
  Completer<void>? revisionGate;

  @override
  Future<ForumPostRevisionDetail> fetchPostRevision({
    required int postId,
    required int revisionId,
  }) async {
    final gate = revisionGate;
    if (gate != null) await gate.future;
    return super.fetchPostRevision(postId: postId, revisionId: revisionId);
  }
}

Widget _wrap(FakeForumApi api) => ProviderScope(
  overrides: [forumApiProvider.overrideWithValue(api)],
  child: const MaterialApp(
    home: Scaffold(body: ForumEditHistorySheet(postId: 2, topicId: 10)),
  ),
);

ListTile _tile(WidgetTester tester, String name) =>
    tester.widget<ListTile>(find.widgetWithText(ListTile, name));

void main() {
  group('ForumEditHistorySheet (F124)', () {
    testWidgets('a revision being fetched shows a spinner and the rows are '
        'disabled until it arrives', (tester) async {
      final gate = Completer<void>();
      final api = _GatedRevisionApi()
        ..revisionGate = gate
        ..revisions = [
          revision(id: 7, username: 'alice'),
          revision(id: 8, username: 'bob'),
        ]
        ..revisionDetails = {7: revisionDetail(id: 7)};

      await tester.pumpWidget(_wrap(api));
      await tester.pumpAndSettle();

      await tester.tap(find.text('alice'));
      await tester.pump();

      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'alice'),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(_tile(tester, 'alice').onTap, isNull);
      expect(_tile(tester, 'bob').onTap, isNull);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('Older wording'), findsOneWidget);
    });

    testWidgets('a failed fetch re-enables the rows', (tester) async {
      final api = _GatedRevisionApi()
        ..revisions = [revision(id: 9, username: 'alice')];

      await tester.pumpWidget(_wrap(api));
      await tester.pumpAndSettle();

      await tester.tap(find.text('alice'));
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load that revision."), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_tile(tester, 'alice').onTap, isNotNull);
    });

    testWidgets('a recent revision is titled with an absolute date and time, '
        'not "Revision from 5m"', (tester) async {
      final createdAt = DateTime.now().subtract(const Duration(minutes: 5));
      final api = FakeForumApi()
        ..revisions = [revision(id: 7, username: 'alice', createdAt: createdAt)]
        ..revisionDetails = {7: revisionDetail(id: 7, createdAt: createdAt)};

      await tester.pumpWidget(_wrap(api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('alice'));
      await tester.pumpAndSettle();

      final title = tester
          .widget<Text>(find.textContaining('Revision from'))
          .data!;
      expect(
        title,
        matches(
          RegExp(
            r'^Revision from \d{1,2} [A-Z][a-z]{2} \d{4}, '
            r'\d{1,2}:\d{2} (AM|PM)$',
          ),
        ),
      );
    });
  });
}
