// Composer round-trip tests for the rich-text marker grammar (todo 314):
// compose -> submit -> render, one test per mark, asserting the exact
// captured body block AND the rendered styling (not just controller state
// or text presence) — plus the ForumComposeArgs.edit / parseForumRichHtmlToMarkup
// interaction. Split out of forum_read_path_test.dart (already 600+ lines)
// rather than growing that file further.
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/forum/forum_format.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/models/forum_rich_text_markup.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_composer_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_image_picker.dart';
import 'package:plant_community_mobile/features/forum/widgets/forum_body_renderer.dart';
import 'package:plant_community_mobile/features/forum/widgets/forum_mention_suggestions.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../support/forum_test_support.dart';

/// Concatenates all text in a [TextSpan] tree, in document order — enough to
/// assert "these lines, in this order" without depending on style.
String _flattenText(InlineSpan span) {
  final buffer = StringBuffer();
  void visit(InlineSpan s) {
    if (s is TextSpan) {
      if (s.text != null) buffer.write(s.text);
      s.children?.forEach(visit);
    }
  }

  visit(span);
  return buffer.toString();
}

/// Finds the first [TextSpan] (in document order) whose text exactly equals
/// [text], anywhere in the tree rooted at [span].
TextSpan? _findSpanWithText(InlineSpan span, String text) {
  TextSpan? found;
  void visit(InlineSpan s) {
    if (found != null) return;
    if (s is TextSpan) {
      if (s.text == text) {
        found = s;
        return;
      }
      s.children?.forEach(visit);
    }
  }

  visit(span);
  return found;
}

Future<void> _pumpComposer(
  WidgetTester tester,
  FakeForumApi api, {
  ForumComposeArgs? args,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        forumApiProvider.overrideWithValue(api),
        authServiceProvider.overrideWith(() => FakeAuthService(loggedIn: true)),
      ],
      child: MaterialApp(
        home: ForumComposerScreen(
          args: args ?? const ForumComposeArgs.reply(topicId: 10),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<TextSpan> _pumpRenderedBody(
  WidgetTester tester,
  List<Map<String, dynamic>> capturedBody, {
  void Function(String href)? onOpenLink,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ForumBodyRenderer(
          parseForumBody(capturedBody),
          onOpenLink: onOpenLink,
        ),
      ),
    ),
  );
  await tester.pump();
  final text = tester.widget<Text>(find.byType(Text));
  return text.textSpan as TextSpan;
}

void main() {
  _backGuardTests();
  _errorPlacementTests();
  _inFlightSubmitTests();
  group('rich text composer round-trip (todo 314) — compose -> submit -> '
      'render, one test per mark', () {
    testWidgets('bold', (tester) async {
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.published;
      await _pumpComposer(tester, api);

      await tester.enterText(find.byType(TextField), 'a **bold** word');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(api.createReplyBodies.single, [
        {'type': 'paragraph', 'value': 'a <strong>bold</strong> word'},
      ]);

      final root = await _pumpRenderedBody(
        tester,
        api.createReplyBodies.single,
      );
      final span = _findSpanWithText(root, 'bold');
      expect(span, isNotNull);
      expect(span!.style?.fontWeight, FontWeight.bold);
    });

    testWidgets('italic', (tester) async {
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.published;
      await _pumpComposer(tester, api);

      await tester.enterText(find.byType(TextField), 'a _italic_ word');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(api.createReplyBodies.single, [
        {'type': 'paragraph', 'value': 'a <em>italic</em> word'},
      ]);

      final root = await _pumpRenderedBody(
        tester,
        api.createReplyBodies.single,
      );
      final span = _findSpanWithText(root, 'italic');
      expect(span, isNotNull);
      expect(span!.style?.fontStyle, FontStyle.italic);
    });

    testWidgets('inline code', (tester) async {
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.published;
      await _pumpComposer(tester, api);

      await tester.enterText(find.byType(TextField), 'a `code` word');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(api.createReplyBodies.single, [
        {'type': 'paragraph', 'value': 'a <code>code</code> word'},
      ]);

      final root = await _pumpRenderedBody(
        tester,
        api.createReplyBodies.single,
      );
      final span = _findSpanWithText(root, 'code');
      expect(span, isNotNull);
      expect(span!.style?.fontFamily, 'monospace');
    });

    testWidgets('link', (tester) async {
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.published;
      await _pumpComposer(tester, api);

      await tester.enterText(
        find.byType(TextField),
        'a [my plant](https://example.com) word',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(api.createReplyBodies.single, [
        {
          'type': 'paragraph',
          'value': 'a <a href="https://example.com">my plant</a> word',
        },
      ]);

      final tappedHrefs = <String>[];
      final root = await _pumpRenderedBody(
        tester,
        api.createReplyBodies.single,
        onOpenLink: tappedHrefs.add,
      );
      final span = _findSpanWithText(root, 'my plant');
      expect(span, isNotNull);
      expect(span!.recognizer, isA<TapGestureRecognizer>());
      (span.recognizer as TapGestureRecognizer).onTap!();
      expect(tappedHrefs, ['https://example.com']);
    });

    testWidgets('list', (tester) async {
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.published;
      await _pumpComposer(tester, api);

      await tester.enterText(find.byType(TextField), '- one\n- two');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(api.createReplyBodies.single, [
        {'type': 'paragraph', 'value': '<ul><li>one</li><li>two</li></ul>'},
      ]);

      final root = await _pumpRenderedBody(
        tester,
        api.createReplyBodies.single,
      );
      // Bullet-prefixed lines, in order — not just that "one" and "two" are
      // present somewhere in the tree.
      expect(_flattenText(root), '•  one\n•  two');
    });
  });

  group('ForumComposeArgs.edit / parseForumRichHtmlToMarkup interaction '
      '(todo 314)', () {
    testWidgets(
      'a post whose body is exactly what the generator produces for marker '
      'text containing a mark opens rich-editable with the original marker '
      'text intact',
      (tester) async {
        final html = generateForumRichHtml('a **bold** word');
        final editedPost = post(
          id: 7,
          body: [ParagraphBlock(html)],
          canEdit: true,
        );

        await _pumpComposer(
          tester,
          FakeForumApi(),
          args: ForumComposeArgs.edit(post: editedPost),
        );

        // The raw marker text is intact in the field — not the HTML, not
        // stripped/escaped tag soup.
        expect(find.text('a **bold** word'), findsOneWidget);
        // No "can't show this yet" warning banner — this post IS fully
        // editable.
        expect(find.textContaining("can't show here yet"), findsNothing);
      },
    );

    testWidgets(
      'a post with markup outside the parser\'s grammar (e.g. a mention '
      'span) still falls back to the existing plain-text/warning-banner '
      'path, unchanged from today\'s behavior',
      (tester) async {
        final editedPost = post(
          id: 7,
          body: const [
            ParagraphBlock('Ping <span class="mention">@bob</span> please'),
          ],
          canEdit: true,
        );

        await _pumpComposer(
          tester,
          FakeForumApi(),
          args: ForumComposeArgs.edit(post: editedPost),
        );

        // Falls back exactly like todo 292's original behavior: the field is
        // left empty and the warning banner is shown, not a corrupted or
        // partially-parsed reconstruction.
        expect(find.textContaining("can't show here yet"), findsOneWidget);
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, isEmpty);
      },
    );
  });

  group('editing a post the server turned into a video card (todo 421)', () {
    testWidgets('a lone embed block opens as its URL, editable, with no '
        'warning', (tester) async {
      // The server stores a link-only post as one embed block, so without
      // this the author's own post opened blank with a warning.
      final editedPost = post(
        id: 7,
        body: const [EmbedBlock(url: 'https://youtu.be/dQw4w9WgXcQ?si=x')],
        canEdit: true,
      );

      await _pumpComposer(
        tester,
        FakeForumApi(),
        args: ForumComposeArgs.edit(post: editedPost),
      );

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'https://youtu.be/dQw4w9WgXcQ?si=x');
      expect(find.textContaining("can't show here yet"), findsNothing);
    });

    testWidgets('a URL with a marker character round-trips escaped, like a '
        'paragraph does', (tester) async {
      const url = 'https://www.youtube.com/watch?v=ab_cd_efghi';
      final args = ForumComposeArgs.edit(
        post: post(id: 7, body: const [EmbedBlock(url: url)], canEdit: true),
      );

      expect(args.initialBodyText, escapeMarkerChars(url));
      expect(args.hasNonTextContent, isFalse);
      // Re-posting the field sends back exactly the URL.
      expect(generateForumRichHtml(args.initialBodyText), url);
    });

    // Since todo 655 a paragraph next to an embed is what the server makes
    // of a video on its own line, so it opens editable (pinned in
    // forum_composer_link_preview_test.dart); a block the composer cannot
    // write still warns.
    test('an embed next to a block the composer cannot write still warns', () {
      final args = ForumComposeArgs.edit(
        post: post(
          id: 7,
          body: const [
            HeadingBlock('Watch this'),
            EmbedBlock(url: 'https://youtu.be/dQw4w9WgXcQ'),
          ],
        ),
      );
      expect(args.hasNonTextContent, isTrue);
      expect(args.initialBodyText, isEmpty);
    });
  });

  group('rich-text toolbar <-> composer reactivity (todo 314)', () {
    testWidgets('tapping a toolbar button (without typing through the IME) '
        're-evaluates the Post button\'s enabled state — controller.value '
        'assignment does not fire TextField.onChanged', (tester) async {
      await _pumpComposer(tester, FakeForumApi());

      // Empty body: Post starts disabled.
      var postButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Post'),
      );
      expect(postButton.onPressed, isNull);

      // Focus the (empty) field first so it has a real, valid selection —
      // then tap the bulleted-list button, which mutates the controller
      // programmatically, exactly as every toolbar button does.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.tap(find.byIcon(LucideIcons.list));
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isNotEmpty);

      postButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Post'),
      );
      expect(postButton.onPressed, isNotNull);
    });

    testWidgets(
      'the link dialog rejects a disallowed URL with an error message, '
      'and inserts valid markup on retry',
      (tester) async {
        await _pumpComposer(tester, FakeForumApi());

        // Focus the body field first so it has a real, valid selection —
        // `insertLink` is a defensive no-op against an invalid one (e.g.
        // the untouched default TextEditingValue's collapsed(-1)).
        await tester.tap(find.byType(TextField));
        await tester.pump();

        await tester.tap(find.byIcon(LucideIcons.link));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byType(CupertinoTextField),
          'javascript:alert(1)',
        );
        await tester.tap(find.widgetWithText(TextButton, 'Insert'));
        await tester.pump();

        expect(find.textContaining('Enter a valid http(s)'), findsOneWidget);
        // The dialog is still open — no markup was inserted.
        expect(find.byType(CupertinoTextField), findsOneWidget);

        await tester.enterText(
          find.byType(CupertinoTextField),
          'https://example.com',
        );
        await tester.tap(find.widgetWithText(TextButton, 'Insert'));
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(find.byType(TextField));
        expect(
          field.controller!.text,
          '[https://example.com](https://example.com)',
        );
      },
    );
  });
}

/// The composer behind a real route, so `pageBack()` hits an AppBar back
/// button that goes through `Navigator.maybePop` (which is what PopScope
/// governs) — as `home:` the composer would be the root route.
Future<void> _pumpComposerBehindHome(
  WidgetTester tester,
  FakeForumApi api, {
  ForumComposeArgs args = const ForumComposeArgs.reply(topicId: 10),
  ForumImagePicker imagePicker = const DeviceForumImagePicker(),
  void Function(Object? result)? onResult,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        forumApiProvider.overrideWithValue(api),
        authServiceProvider.overrideWith(() => FakeAuthService(loggedIn: true)),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final result = await Navigator.of(context).push(
                  MaterialPageRoute<Object?>(
                    builder: (_) => ForumComposerScreen(
                      args: args,
                      imagePicker: imagePicker,
                    ),
                  ),
                );
                onResult?.call(result);
              },
              child: const Text('open composer'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open composer'));
  await tester.pumpAndSettle();
}

/// Audit 2026-11-24 F115: an error must be on screen where the member acted,
/// and announced, not at the top of a form scrolled away from it.
void _errorPlacementTests() {
  group('composer errors (F115)', () {
    Future<void> smallScreen(WidgetTester tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    /// Steps the form itself: a drag would land on the body field.
    Future<void> scrollTo(WidgetTester tester, Finder target) async {
      final form = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      form.jumpTo(0);
      await tester.pump();
      while (target.hitTestable().evaluate().isEmpty &&
          form.pixels < form.maxScrollExtent) {
        form.jumpTo((form.pixels + 50).clamp(0, form.maxScrollExtent));
        await tester.pump();
      }
    }

    void expectVisibleAndAnnounced(WidgetTester tester, String message) {
      final text = find.text(message);
      expect(text.hitTestable(), findsOneWidget);
      final rect = tester.getRect(text);
      expect(rect.top, greaterThanOrEqualTo(kToolbarHeight));
      expect(rect.bottom, lessThanOrEqualTo(480));
      expect(
        tester
            .getSemantics(text)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
    }

    testWidgets('a refused post shows its error beside Post', (tester) async {
      final semantics = tester.ensureSemantics();
      await smallScreen(tester);
      const message = 'The quote does not match the quoted post.';
      final api = FakeForumApi()
        ..failCreateReplyWith = ApiException(message, statusCode: 400);
      await _pumpComposerBehindHome(
        tester,
        api,
        args: const ForumComposeArgs.reply(
          topicId: 10,
          quote: ForumQuoteDraft(
            postId: 2,
            text: 'Water it less.',
            authorName: 'Bob',
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'line\n' * 12);
      await tester.pumpAndSettle();
      final postButton = find.widgetWithText(FilledButton, 'Post');
      await scrollTo(tester, postButton);
      await tester.tap(postButton);
      await tester.pumpAndSettle();

      expectVisibleAndAnnounced(tester, message);
      expect(postButton.hitTestable(), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a refused photo shows its error on screen', (tester) async {
      final semantics = tester.ensureSemantics();
      await smallScreen(tester);
      const message = 'That photo is over 10 MB. Pick a smaller one.';
      await _pumpComposerBehindHome(
        tester,
        FakeForumApi(),
        args: const ForumComposeArgs.topic(
          boardSlug: 'help',
          boardTitle: 'Help',
          canPoll: true,
        ),
        imagePicker: FakeForumImagePicker(
          throwOnPick: ApiException(message, statusCode: 413),
        ),
      );
      await tester.enterText(find.byType(TextField).last, 'line\n' * 12);
      await tester.pumpAndSettle();
      final addPoll = find.widgetWithText(OutlinedButton, 'Add poll');
      await scrollTo(tester, addPoll);
      await tester.tap(addPoll);
      await tester.pumpAndSettle();
      final addPhoto = find.widgetWithText(OutlinedButton, 'Add photo');
      await scrollTo(tester, addPhoto);
      await tester.tap(addPhoto);
      await tester.pumpAndSettle();

      expectVisibleAndAnnounced(tester, message);
      semantics.dispose();
    });

    // Audit F48: a forum's own 403 reason (closed board, no reply or
    // attach permission) is shown, not the generic permission line.
    testWidgets('a forum_* 403 shows the server reason', (tester) async {
      const message = 'This forum is closed to new topics and replies.';
      final api = FakeForumApi()
        ..failCreateReplyWith = ApiException(
          message,
          statusCode: 403,
          code: 'forum_closed',
        );
      await _pumpComposerBehindHome(tester, api);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(find.text(message), findsOneWidget);
      expect(find.text("You don't have permission to do that."), findsNothing);
    });

    testWidgets('a bare 403 still shows the generic permission line', (
      tester,
    ) async {
      final api = FakeForumApi()
        ..failCreateReplyWith = ApiException(
          'You do not have permission to perform this action.',
          statusCode: 403,
          code: 'permission_denied',
        );
      await _pumpComposerBehindHome(tester, api);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(
        find.text("You don't have permission to do that."),
        findsOneWidget,
      );
    });
  });
}

void _backGuardTests() {
  group('unsent-draft back guard (audit 2026-09-04 L8)', () {
    testWidgets('back with unsent text asks first; Keep editing stays', (
      tester,
    ) async {
      await _pumpComposerBehindHome(tester, FakeForumApi());
      await tester.enterText(find.byType(TextField), 'half written');
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Discard draft?'), findsOneWidget);

      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.byType(ForumComposerScreen), findsOneWidget);
      expect(find.text('half written'), findsOneWidget);
    });

    testWidgets('a title alone (topic mode) is unsent input too', (
      tester,
    ) async {
      // Each arm of _hasUnsentInput needs its own case (Phase 6 review):
      // title-only is reachable only in topic mode.
      await _pumpComposerBehindHome(
        tester,
        FakeForumApi(),
        args: const ForumComposeArgs.topic(boardSlug: 'general'),
      );
      await tester.enterText(find.byType(TextField).first, 'Only a title');
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Discard draft?'), findsOneWidget);
    });

    testWidgets('an attached image with no text is unsent input too', (
      tester,
    ) async {
      await _pumpComposerBehindHome(
        tester,
        FakeForumApi(),
        imagePicker: FakeForumImagePicker(nextPath: '/tmp/leaf.jpg'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add photo'));
      // Bounded pumps, not pumpAndSettle: the thumbnail's CachedNetworkImage
      // spinner never resolves in the blocked-network harness (see the
      // attach test in forum_read_path_test.dart).
      await tester.pump();
      await tester.pump();
      expect(find.widgetWithText(OutlinedButton, 'Add photo'), findsNothing);

      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Discard draft?'), findsOneWidget);
    });

    testWidgets('an untouched edit leaves without a prompt', (tester) async {
      // The edit-mode arm compares against the post as it was opened
      // (code review round 2, PR #629): nothing changed → nothing to lose.
      final editedPost = post(
        id: 7,
        body: [ParagraphBlock(generateForumRichHtml('as opened'))],
        canEdit: true,
      );
      await _pumpComposerBehindHome(
        tester,
        FakeForumApi(),
        args: ForumComposeArgs.edit(post: editedPost),
      );
      expect(find.text('as opened'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Discard draft?'), findsNothing);
      expect(find.byType(ForumComposerScreen), findsNothing);
    });

    testWidgets('a changed edit asks before discarding', (tester) async {
      final editedPost = post(
        id: 7,
        body: [ParagraphBlock(generateForumRichHtml('as opened'))],
        canEdit: true,
      );
      await _pumpComposerBehindHome(
        tester,
        FakeForumApi(),
        args: ForumComposeArgs.edit(post: editedPost),
      );
      await tester.enterText(find.byType(TextField), 'as opened, revised');
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Discard draft?'), findsOneWidget);
    });

    testWidgets('Discard leaves the composer', (tester) async {
      await _pumpComposerBehindHome(tester, FakeForumApi());
      await tester.enterText(find.byType(TextField), 'half written');
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(find.byType(ForumComposerScreen), findsNothing);
    });

    testWidgets('back with nothing typed leaves without a prompt', (
      tester,
    ) async {
      await _pumpComposerBehindHome(tester, FakeForumApi());

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Discard draft?'), findsNothing);
      expect(find.byType(ForumComposerScreen), findsNothing);
    });

    testWidgets('a moderation-queued submit pops without a prompt', (
      tester,
    ) async {
      // The text is still in the controllers behind the pending view, but it
      // has been sent — back must not ask to discard it (Phase 6 review).
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.pending;
      await _pumpComposerBehindHome(tester, api);
      await tester.enterText(find.byType(TextField), 'queued');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();
      expect(find.byType(ForumComposerScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Discard draft?'), findsNothing);
      expect(find.byType(ForumComposerScreen), findsNothing);
    });

    testWidgets('a successful submit still pops without a prompt', (
      tester,
    ) async {
      final api = FakeForumApi()..replyStatus = ForumModerationStatus.published;
      await _pumpComposerBehindHome(tester, api);
      await tester.enterText(find.byType(TextField), 'sent');
      await tester.pump();

      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pumpAndSettle();

      expect(find.text('Discard draft?'), findsNothing);
      expect(find.byType(ForumComposerScreen), findsNothing);
    });
  });

  group('editing a post the server turned into a link card (todo 428)', () {
    test('a single card offers its URL, like a video card', () {
      const url = 'https://example.com/a_b?c=1';
      final args = ForumComposeArgs.edit(
        post: post(
          id: 7,
          body: const [LinkPreviewBlock(url: url, title: 'A page')],
          canEdit: true,
        ),
      );

      expect(args.initialBodyText, escapeMarkerChars(url));
      expect(args.hasNonTextContent, isFalse);
      // Re-posting the field sends back exactly the URL.
      expect(generateForumRichHtml(args.initialBodyText), url);
    });

    // Since todo 655 a paragraph next to a card is what the server makes of
    // a link on its own line, so it opens editable (pinned in
    // forum_composer_link_preview_test.dart); a block the composer cannot
    // write still warns.
    test('a card next to a block the composer cannot write still warns', () {
      final args = ForumComposeArgs.edit(
        post: post(
          id: 7,
          body: const [
            HeadingBlock('Look at this'),
            LinkPreviewBlock(url: 'https://example.com/'),
          ],
        ),
      );

      expect(args.hasNonTextContent, isTrue);
      expect(args.initialBodyText, isEmpty);
    });

    // Review round 2 (todo 655): two paragraphs with no card between them
    // are a paragraph break, which a '\n' join would collapse on save.
    test('two adjacent paragraphs still warn, with or without a card', () {
      for (final body in const [
        [ParagraphBlock('One'), ParagraphBlock('Two')],
        [
          ParagraphBlock('One'),
          ParagraphBlock('Two'),
          LinkPreviewBlock(url: 'https://example.com/'),
        ],
      ]) {
        final args = ForumComposeArgs.edit(post: post(id: 7, body: body));

        expect(args.hasNonTextContent, isTrue, reason: '$body');
        expect(args.initialBodyText, isEmpty, reason: '$body');
      }
    });

    test('a card with no usable link offers nothing and warns', () {
      final args = ForumComposeArgs.edit(
        post: post(id: 7, body: const [LinkPreviewBlock(url: '')]),
      );

      expect(args.hasNonTextContent, isTrue);
      expect(args.initialBodyText, isEmpty);
    });
  });
}

/// Audit 2026-11-24 F31 / F116: while Post is in flight the draft is being
/// sent, so back must not offer to discard it, and nothing the request was
/// built from may change under it.
void _inFlightSubmitTests() {
  group('a submit in flight', () {
    testWidgets('back does not ask to discard, and the result still arrives', (
      tester,
    ) async {
      final gate = Completer<void>();
      final api = FakeForumApi()..createReplyGate = gate;
      final results = <Object?>[];
      await _pumpComposerBehindHome(tester, api, onResult: results.add);
      await tester.enterText(find.byType(TextField), 'sending');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pump();

      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Discard draft?'), findsNothing);
      expect(find.byType(ForumComposerScreen), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ForumComposerScreen), findsNothing);
      expect(results, [true]);
    });

    testWidgets('photo and poll controls are disabled', (tester) async {
      final gate = Completer<void>();
      final api = FakeForumApi()..createTopicGate = gate;
      await _pumpComposerBehindHome(
        tester,
        api,
        args: const ForumComposeArgs.topic(boardSlug: 'help', canPoll: true),
      );
      await tester.enterText(find.byType(TextField).first, 'A title');
      await tester.enterText(find.byType(TextField).at(1), 'A body');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pump();

      bool enabled(String label) => tester
          .widget<ButtonStyleButton>(find.widgetWithText(OutlinedButton, label))
          .enabled;
      expect(enabled('Add photo'), isFalse);
      expect(enabled('Choose from your photos'), isFalse);
      expect(enabled('Add poll'), isFalse);

      gate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('an open poll form and Remove photo are disabled', (
      tester,
    ) async {
      final gate = Completer<void>();
      final api = FakeForumApi()..createTopicGate = gate;
      await _pumpComposerBehindHome(
        tester,
        api,
        args: const ForumComposeArgs.topic(boardSlug: 'help', canPoll: true),
        imagePicker: FakeForumImagePicker(nextPath: '/tmp/leaf.jpg'),
      );
      await tester.enterText(find.byType(TextField).first, 'A title');
      await tester.enterText(find.byType(TextField).at(1), 'A body');
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add photo'));
      // Bounded pumps: the thumbnail spinner never settles in the harness.
      await tester.pump();
      await tester.pump();
      final addPoll = find.widgetWithText(OutlinedButton, 'Add poll');
      await tester.ensureVisible(addPoll);
      await tester.pump();
      await tester.tap(addPoll);
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextField, 'Question'),
        'Which pot?',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Option 1'),
        'Clay',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Option 2'),
        'Plastic',
      );
      await tester.pump();
      final post = find.widgetWithText(FilledButton, 'Post');
      await tester.ensureVisible(post);
      await tester.pump();
      await tester.tap(post);
      await tester.pump();

      IconButton iconButton(String tooltip) => tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip(tooltip),
          matching: find.byType(IconButton),
        ),
      );
      expect(iconButton('Remove photo').onPressed, isNull);
      expect(iconButton('Remove poll').onPressed, isNull);
      for (final label in ['Question', 'Option 1', 'Option 2']) {
        expect(
          tester
              .widget<TextField>(find.widgetWithText(TextField, label))
              .enabled,
          isFalse,
          reason: label,
        );
      }
      expect(
        tester
            .widget<ButtonStyleButton>(
              find.widgetWithText(OutlinedButton, 'Add option'),
            )
            .enabled,
        isFalse,
      );

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('typing in the body, the toolbar and Remove quote change '
        'nothing', (tester) async {
      final gate = Completer<void>();
      final api = FakeForumApi()..createReplyGate = gate;
      await _pumpComposerBehindHome(
        tester,
        api,
        args: const ForumComposeArgs.reply(
          topicId: 10,
          quote: ForumQuoteDraft(
            postId: 2,
            text: 'Water it less.',
            authorName: 'Bob',
          ),
        ),
      );
      final body = find.byType(TextField);
      await tester.enterText(body, 'sending');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pump();

      String bodyText() => tester.widget<TextField>(body).controller!.text;
      await _typeWhileInFlight(tester, body, 'changed');
      expect(bodyText(), 'sending');
      await tester.tap(find.byTooltip('Bold'));
      await tester.pump();
      expect(bodyText(), 'sending');
      await tester.tap(find.byTooltip('Remove quote'));
      await tester.pump();
      expect(find.text('Water it less.'), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();
      expect(api.createReplyBodies.single.first['type'], 'post_quote');
    });

    testWidgets('typing in the title changes nothing', (tester) async {
      final gate = Completer<void>();
      final api = FakeForumApi()..createTopicGate = gate;
      await _pumpComposerBehindHome(
        tester,
        api,
        args: const ForumComposeArgs.topic(boardSlug: 'help'),
      );
      final title = find.byType(TextField).first;
      await tester.enterText(title, 'A title');
      await tester.enterText(find.byType(TextField).at(1), 'A body');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pump();

      await _typeWhileInFlight(tester, title, 'Another title');
      expect(tester.widget<TextField>(title).controller!.text, 'A title');

      gate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('a mention suggestion cannot be inserted', (tester) async {
      final gate = Completer<void>();
      final api = FakeForumApi()
        ..createReplyGate = gate
        ..mentionUsers = [mentionUser('alice')];
      await _pumpComposerBehindHome(tester, api);
      final body = find.byType(TextField);
      await tester.enterText(body, 'Thanks @al');
      await tester.pump(forumMentionDebounce);
      await tester.pump();
      final alice = find.descendant(
        of: find.byType(ForumMentionSuggestions),
        matching: find.text('@alice'),
      );
      expect(alice, findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Post'));
      await tester.pump();

      if (alice.evaluate().isNotEmpty) {
        await tester.tap(alice, warnIfMissed: false);
        await tester.pump();
      }
      expect(tester.widget<TextField>(body).controller!.text, 'Thanks @al');

      gate.complete();
      await tester.pumpAndSettle();
    });
  });
}

/// Tries to type into [field] while a submit is in flight. A read-only
/// field attaches no keyboard, so the harness has nothing to type into;
/// that counts as "typing had no effect", which the caller then asserts.
Future<void> _typeWhileInFlight(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await tester.showKeyboard(field);
  if (tester.testTextInput.isRegistered && tester.testTextInput.hasAnyClients) {
    tester.testTextInput.enterText(text);
  }
  await tester.pump();
}
