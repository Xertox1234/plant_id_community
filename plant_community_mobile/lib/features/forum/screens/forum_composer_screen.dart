import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../services/api_service.dart';
import '../../../services/auth_service.dart';
import '../forum_errors.dart';
import '../forum_format.dart';
import '../models/forum_rich_text_markup.dart';
import '../models/models.dart';
import '../providers/forum_providers.dart';
import '../services/forum_api.dart';
import '../services/forum_composer_controller.dart';
import '../services/forum_image_picker.dart';
import '../services/forum_photo_downscale.dart';
import '../utils/forum_embed_url.dart';
import '../widgets/forum_my_images_grid.dart';
import '../widgets/forum_mention_suggestions.dart';
import '../widgets/forum_notice_banner.dart';
import '../widgets/forum_rich_text_toolbar.dart';
import '../widgets/link_preview_card_view.dart';
import '../widgets/poll_draft_form.dart';

/// Which kind of content the composer creates.
enum ForumComposeMode { topic, reply, edit }

/// Navigation arguments for [ForumComposerScreen], passed as go_router `extra`.
class ForumComposeArgs {
  /// A new topic in [boardSlug]. [canPoll] is the forum's `can_poll` for
  /// the viewer: without it the poll form is not offered (the server would
  /// refuse the poll anyway).
  const ForumComposeArgs.topic({
    required this.boardSlug,
    this.boardTitle,
    this.canPoll = false,
  }) : mode = ForumComposeMode.topic,
       topicId = null,
       postId = null,
       initialBodyText = '',
       hasNonTextContent = false,
       quote = null;

  /// Reply to [topicId]. [quote] (the "Quote" action, todo 342) pre-fills a
  /// read-only, removable quote card above the body field — sent as a
  /// structured `post_quote` block `{post, text}`, never folded into the
  /// paragraph; the server resolves the attribution from the post id.
  const ForumComposeArgs.reply({required this.topicId, this.quote})
    : mode = ForumComposeMode.reply,
      boardSlug = null,
      boardTitle = null,
      postId = null,
      initialBodyText = '',
      hasNonTextContent = false,
      canPoll = false;

  /// Edit an existing post (todo 292). [parseForumRichHtmlToMarkup] is tried
  /// first (todo 314): when the body is a single paragraph block whose HTML
  /// is within the five-mark grammar it emits, [initialBodyText] is the
  /// reconstructed marker text and the post opens fully rich-editable — a
  /// deliberate side effect is that a web-authored post using only those
  /// five marks becomes editable here too (nothing new is trusted: the
  /// server re-sanitizes on every save regardless of origin). Anything
  /// outside that grammar falls back to the existing plain-text logic. A
  /// body of several such paragraphs with link cards and embeds between them
  /// (what the server makes of a link on its own line, todo 655) opens
  /// editable too. Any other body cannot be pre-filled without losing
  /// content, so [initialBodyText] is left empty and [hasNonTextContent] is
  /// true, so the screen can warn rather than silently discard it on submit.
  factory ForumComposeArgs.edit({required ForumPost post}) {
    // The server stores a link posted on its own as one card: an embed block
    // for a video (todo 421), a link_preview block for any other page (todo
    // 428), and since todo 655 a link on its own line between text is split
    // out into a card of its own. So a body made only of paragraphs, cards
    // and embeds is still what this composer wrote: rebuild its text in body
    // order, each card or embed as its URL on its own line. Saving it
    // unchanged sends the same lines back <br>-joined, which the server
    // splits the same way again, reusing every stored card with no refetch.
    final parts = <String>[];
    ForumBodyBlock? previous;
    for (final block in post.body) {
      // Two paragraphs side by side are never what the split makes (its text
      // runs always have a card or embed between them): they are a
      // paragraph break this composer cannot write, and joining them with
      // one '\n' would collapse it into a line break on save.
      final adjacentParagraphs =
          block is ParagraphBlock && previous is ParagraphBlock;
      previous = block;
      final part = adjacentParagraphs
          ? null
          : switch (block) {
              EmbedBlock(:final url) || LinkPreviewBlock(:final url)
                  when url.isNotEmpty =>
                escapeMarkerChars(url),
              ParagraphBlock(:final html) => _editableParagraphText(html),
              _ => null,
            };
      if (part == null) {
        // Anything else (a heading, an image, a quote, a code block, markup
        // outside the composer's grammar) cannot be pre-filled without losing
        // content: open empty and warn rather than silently discard it.
        return ForumComposeArgs._edit(
          postId: post.id,
          initialBodyText: '',
          hasNonTextContent: true,
        );
      }
      parts.add(part);
    }
    return ForumComposeArgs._edit(
      postId: post.id,
      initialBodyText: parts.join('\n'),
      hasNonTextContent: parts.isEmpty,
    );
  }

  /// One paragraph's HTML as composer text: [parseForumRichHtmlToMarkup]
  /// first (todo 314), so a post within the five-mark grammar stays rich
  /// editable, else the plain-text reverse of [buildParagraphBody]'s
  /// escaping when the HTML is only escaped text and `<br>`
  /// ([isSingleEditableParagraph]'s test, on this block). `null` for real
  /// markup outside the grammar.
  static String? _editableParagraphText(String html) {
    final markup = parseForumRichHtmlToMarkup(html);
    if (markup != null) return markup;
    return isSingleEditableParagraph([ParagraphBlock(html)])
        ? plainTextFromParagraphHtml(html)
        : null;
  }

  const ForumComposeArgs._edit({
    required this.postId,
    required this.initialBodyText,
    required this.hasNonTextContent,
  }) : mode = ForumComposeMode.edit,
       boardSlug = null,
       boardTitle = null,
       topicId = null,
       quote = null,
       canPoll = false;

  final ForumComposeMode mode;
  final String? boardSlug;
  final String? boardTitle;
  final int? topicId;
  final int? postId;
  final String initialBodyText;
  final bool hasNonTextContent;
  final ForumQuoteDraft? quote;
  final bool canPoll;
}

/// Compose a new topic or a reply. Holds one [ForumComposerController] for the
/// screen's lifetime, so every retry of a failed submit reuses the same
/// `Idempotency-Key` and the backend replays rather than duplicating. Pops
/// `true` when content is published (caller refreshes); handles the
/// pending-moderation ("notify-and-return") outcome inline.
class ForumComposerScreen extends ConsumerStatefulWidget {
  const ForumComposerScreen({
    super.key,
    required this.args,
    this.imagePicker = const DeviceForumImagePicker(),
    this.pickPollCloseTime = pickForumPollCloseTime,
  });

  final ForumComposeArgs args;

  /// Wrapped behind an interface so tests can inject a fake without touching
  /// platform channels — see `forum_image_picker.dart`.
  final ForumImagePicker imagePicker;

  /// The poll's closing-time picker, replaceable in tests like [imagePicker].
  final Future<DateTime?> Function(BuildContext context) pickPollCloseTime;

  @override
  ConsumerState<ForumComposerScreen> createState() =>
      _ForumComposerScreenState();
}

class _ForumComposerScreenState extends ConsumerState<ForumComposerScreen> {
  late final ForumApi _api;
  late final ForumComposerController _controller;
  final _titleController = TextEditingController();
  final _bodyController = TextEditingController();

  /// "Describe this photo" (audit F118): the attached image's alt for this
  /// post. Cleared whenever the attachment changes.
  final _altController = TextEditingController();

  bool _submitting = false;
  bool _pending = false;
  String? _error;

  // Image attachment (todo 294) — topic/reply only, not edit (todo 292's
  // text-first edit scope is unchanged here).
  ForumImageBlock? _attachedImage;
  bool _uploadingImage = false;
  String? _imageError;

  /// The poll being written with a new topic; null while the form is closed.
  ForumPollDraft? _poll;

  bool get _supportsPoll => _isTopic && widget.args.canPoll;

  /// The pre-filled quote (reply mode, todo 342), removable with one tap.
  /// Not counted as unsent input: the user never typed it and the Quote
  /// action recreates it in one tap.
  ForumQuoteDraft? _quote;

  /// The links in the draft the server will show as cards (todo 654), and
  /// the preview of the FIRST one, which is the only one fetched: the rest
  /// are counted locally into the "+N more" hint, so a draft of several
  /// links costs one preview request. [_previewUrl] is the link the preview
  /// is for; a reply for any other link is stale and dropped.
  List<String> _cardLinks = const [];
  String? _previewUrl;
  LinkPreviewBlock? _preview;

  /// The debounce, as the web composer's (`TipTapEditor.tsx`): a timer
  /// field, never state, cancelled in [dispose].
  Timer? _previewTimer;
  static const Duration _previewDebounce = Duration(milliseconds: 450);

  bool get _isTopic => widget.args.mode == ForumComposeMode.topic;
  bool get _isEdit => widget.args.mode == ForumComposeMode.edit;
  bool get _supportsImage => !_isEdit;
  bool get _isReply => !_isTopic && !_isEdit;

  /// Set when a reply's 409 turned out to be a lock: a peek read after the
  /// 409 found the topic locked or closed (D20).
  bool _lockedByServer = false;

  static const _lockedNotice =
      'This thread is locked — new replies are disabled.';

  /// D20 (forum live replies): in reply mode the composer watches the topic
  /// the thread beneath it keeps alive, which live updates refresh. Only an
  /// existing topic is watched, so a composer opened alone fetches nothing.
  /// Locked keeps the typed text, disables Post and shows [_lockedNotice].
  bool _topicLocked() {
    if (!_isReply) return false;
    if (_lockedByServer) return true;
    final topic = topicDetailProvider(
      widget.args.topicId!,
      ref.watch(forumViewerProvider),
    );
    if (!ref.read(topic.exists)) return false;
    return ref.watch(topic).asData?.value.isLocked ?? false;
  }

  /// After a reply's 409: a 409 is either an in-flight twin or a lock, and
  /// only the topic itself says which (the status is branched on, never the
  /// server's sentence). A failed read counts as not locked.
  Future<bool> _topicNowLocked() async {
    final topicId = widget.args.topicId!;
    final read = TopicRead(ref.read);
    try {
      final fresh = await _api.fetchTopicDetail(topicId, peek: true);
      final topic = topicDetailProvider(topicId, ref.read(forumViewerProvider));
      if (mounted && ref.read(topic.exists)) {
        ref.read(topic.notifier).applyPeek(fresh, read);
      }
      return fresh.isLocked;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _api = ref.read(forumApiProvider);
    _controller = ForumComposerController(api: _api);
    if (_isEdit) _bodyController.text = widget.args.initialBodyText;
    _quote = widget.args.quote;
    // A listener (not just the body TextField's `onChanged`) so `_canSubmit`
    // re-evaluates when the rich-text toolbar mutates `controller.value`
    // programmatically (todo 314) — `TextField.onChanged` only fires for
    // user-driven edits through the IME, never for a direct `.value =`
    // assignment, so a toolbar-only edit (e.g. tapping bold with nothing
    // else typed) would otherwise leave the Post button's enabled state
    // stale.
    _bodyController.addListener(_onBodyChanged);
    // The title feeds `_hasUnsentInput` (PopScope.canPop is read from the
    // last build), so it needs the same rebuild-on-change as the body.
    _titleController.addListener(_onTitleChanged);
    // An edit opens on its text: preview its links too.
    _updateCardLinks();
  }

  void _onTitleChanged() => setState(() {});

  void _onBodyChanged() => setState(_updateCardLinks);

  /// Re-reads which links will be cards, and when the first one changed,
  /// drops its preview and starts the debounce for the new one.
  void _updateCardLinks() {
    _cardLinks = forumComposerCardLinks(_bodyController.text);
    final first = _cardLinks.isEmpty ? null : _cardLinks.first;
    if (first == _previewUrl) return;
    _previewTimer?.cancel();
    _previewUrl = first;
    _preview = null;
    if (first == null) return;
    _previewTimer = Timer(_previewDebounce, () => _fetchPreview(first));
  }

  /// A failed or throttled preview shows nothing and blocks nothing: the
  /// API maps failures to `null`, and anything it throws is the same.
  Future<void> _fetchPreview(String url) async {
    LinkPreviewBlock? card;
    try {
      card = await _api.fetchLinkPreview(url);
    } catch (_) {
      card = null;
    }
    if (!mounted || url != _previewUrl) return;
    setState(() => _preview = card);
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _bodyController.removeListener(_onBodyChanged);
    _titleController.removeListener(_onTitleChanged);
    _titleController.dispose();
    _bodyController.dispose();
    _altController.dispose();
    super.dispose();
  }

  /// Text (or an attachment) the user typed and has not sent — what a back
  /// gesture would silently throw away (audit 2026-09-04 L8). An edit counts
  /// only if it differs from the post as it was opened.
  bool get _hasUnsentInput {
    if (_isEdit) return _bodyController.text != widget.args.initialBodyText;
    return _titleController.text.trim().isNotEmpty ||
        _bodyController.text.trim().isNotEmpty ||
        _attachedImage != null ||
        !(_poll?.isBlank ?? true);
  }

  Future<bool> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard draft?'),
        content: const Text('Your unsent text will be lost.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return discard ?? false;
  }

  bool get _canSubmit {
    // Blocked while an upload is in flight (code review): otherwise a
    // "Post" tap that lands before the upload resolves submits with
    // `imageId: null` and silently drops the attachment — no error, no
    // retry prompt, and the upload's own success handler later no-ops
    // (post-navigation `!mounted`).
    // Blocked while an upload is in flight (code review): otherwise a
    // "Post" tap that lands before the upload resolves submits with
    // `imageId: null` and silently drops the attachment — no error, no
    // retry prompt, and the upload's own success handler later no-ops
    // (post-navigation `!mounted`).
    if (_uploadingImage) return false;
    final hasText = _bodyController.text.trim().isNotEmpty;
    final hasImage = _supportsImage && _attachedImage != null;
    if (!hasText && !hasImage) return false;
    if (_isTopic && _titleController.text.trim().isEmpty) return false;
    // An open poll form must be complete: the server refuses the whole topic
    // for a poll with no question, under two options or repeated options.
    if (!(_poll?.isValid ?? true)) return false;
    return true;
  }

  Future<void> _addPhoto() async {
    setState(() {
      _uploadingImage = true;
      _imageError = null;
    });
    try {
      // The picker call is INSIDE the try (code review): a platform-level
      // failure (e.g. a previously-denied photo-library permission) must
      // degrade the same way an upload rejection does, not propagate
      // unhandled out of this method.
      final path = await widget.imagePicker.pickImagePath();
      if (path == null) {
        if (!mounted) return;
        setState(() => _uploadingImage = false);
        return;
      }
      final ForumImageBlock image;
      try {
        image = await _controller.uploadImage(filePath: path);
      } finally {
        unawaited(discardForumPhotoCopy(path));
      }
      if (!mounted) return;
      setState(() {
        _attachedImage = image;
        _altController.clear();
        _uploadingImage = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      // The drafted title/body text is untouched by this catch — a failed
      // upload must not cost the user what they already typed (AC2).
      setState(() {
        _uploadingImage = false;
        _imageError = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _uploadingImage = false;
        _imageError = 'Could not upload that photo.';
      });
    }
  }

  /// Attach a photo the user already shared to the forum (todo 374). The
  /// existing image row is referenced by id, so there is no upload, no new
  /// row and no idempotency key; the submit fingerprint already includes the
  /// image id.
  Future<void> _chooseExistingPhoto() async {
    final picked = await showForumMyImagesPicker(context);
    if (picked == null || !mounted) return;
    setState(() {
      _attachedImage = picked;
      _altController.clear();
      _imageError = null;
    });
  }

  void _removePhoto() {
    setState(() {
      _attachedImage = null;
      _altController.clear();
    });
  }

  Future<void> _submit() async {
    if (!_canSubmit || _submitting) return;
    // The time can pass while the topic is being written, and the server
    // refuses a poll that closes in the past.
    final closesAt = _poll?.closesAt;
    if (closesAt != null && !closesAt.isAfter(DateTime.now())) {
      setState(() {
        _error = 'The poll closing time has passed. Pick a later one.';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      if (_isEdit) {
        final result = await _controller.submitEdit(
          postId: widget.args.postId!,
          bodyText: _bodyController.text,
        );
        if (!mounted) return;
        if (result.status.isPending) {
          setState(() {
            _submitting = false;
            _pending = true;
          });
        } else {
          Navigator.of(context).pop(result.post);
        }
        return;
      }
      final ForumModerationStatus status;
      if (_isTopic) {
        final result = await _controller.submitTopic(
          boardSlug: widget.args.boardSlug!,
          title: _titleController.text,
          bodyText: _bodyController.text,
          imageId: _attachedImage?.id,
          imageAlt: _altController.text,
          poll: _poll,
        );
        status = result.status;
      } else {
        final result = await _controller.submitReply(
          topicId: widget.args.topicId!,
          bodyText: _bodyController.text,
          imageId: _attachedImage?.id,
          imageAlt: _altController.text,
          quote: _quote,
        );
        status = result.status;
      }
      if (!mounted) return;
      if (status.isPending) {
        setState(() {
          _submitting = false;
          _pending = true;
        });
      } else {
        Navigator.of(context).pop(true);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 409 && _isReply && await _topicNowLocked()) {
        if (!mounted) return;
        setState(() {
          _submitting = false;
          _lockedByServer = true;
          _error = null;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        _submitting = false;
        // Edit's 409 is a real, permanent state (frozen/locked topic or post
        // — Post.edit_block) as often as it is the create path's transient
        // in-flight-retry race, and the backend's message is already a
        // clear, specific, non-retry-implying sentence ("Post is locked.",
        // "Topic is closed or locked.") — so edit shows it verbatim rather
        // than the generic "tap again to retry" copy below, which would be
        // actively wrong for the frozen/locked case (todo 292 AC3).
        //
        // Everything else goes through the forum's one error mapper (todo
        // 341): a 400 shows the server's own sentence — for a quote that is
        // "One of the quoted posts is not available." / "A post may quote
        // at most 3 other posts." / "A quote may be at most 1000
        // characters." (todo 342) — and a 429 the shared rate-limit line.
        // A 403 coded `forum_*` (a closed forum, no reply, post, poll or
        // attach permission, a locked forum: wagtail_forum api/exceptions.py)
        // shows the server's own sentence, which says what is refused and
        // where (audit F48). Any other 403 (a blocked pair, DRF's bare
        // `PermissionDenied()`) keeps the mapper's generic permission copy.
        // The fallback keeps the client's own network/5xx wording rather
        // than a generic line, so an offline user still learns why.
        _error = switch (e.statusCode) {
          409 when !_isEdit =>
            'Still processing your last attempt — tap Post again to retry.',
          409 => e.message,
          403
              when (e.code?.startsWith('forum_') ?? false) &&
                  e.message.isNotEmpty =>
            e.message,
          _ => forumErrorMessage(
            e,
            fallback: e.message.isNotEmpty
                ? e.message
                : 'Something went wrong. Tap Post to retry.',
          ),
        };
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Something went wrong. Tap Post to retry.';
      });
    }
  }

  /// The first card-to-be, drawn by the reader's own card widget (todo
  /// 654), and the hint counting the rest. A tap does nothing here.
  List<Widget> _linkPreview() {
    final preview = _preview;
    final more = _cardLinks.length - 1;
    return [
      if (preview != null) ...[
        const SizedBox(height: AppSpacing.sm),
        KeyedSubtree(
          key: const ValueKey('composer-link-preview'),
          child: LinkPreviewCardView(card: preview),
        ),
      ],
      if (more > 0)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            more == 1
                ? '+1 more link will show as a card'
                : '+$more more links will show as cards',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
    ];
  }

  String get _what => _isEdit ? 'edit' : (_isTopic ? 'topic' : 'reply');

  @override
  Widget build(BuildContext context) {
    final isAuthenticated = ref.watch(
      authServiceProvider.select((s) => s.isAuthenticated),
    );
    final title = _isEdit ? 'Edit post' : (_isTopic ? 'New topic' : 'Reply');

    // Back with unsent text asks first (audit 2026-09-04 L8). `canPop` only
    // governs maybePop (AppBar back, system back); the explicit
    // `Navigator.pop` after a published submit is unaffected. A pending
    // (moderation-queued) submit keeps the text in the controllers behind
    // the _PendingView, but it HAS been sent — never prompt for it. Back
    // while a submit is in flight does nothing (audit F31): the draft is
    // being sent, and the submit pops with its result when it answers.
    return PopScope(
      canPop: !_submitting && (_pending || !_hasUnsentInput),
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _submitting) return;
        final discard = await _confirmDiscard();
        if (discard && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: !isAuthenticated
                ? _LoginPrompt(
                    action: _isTopic
                        ? 'start a topic'
                        : (_isEdit ? 'edit this post' : 'reply'),
                  )
                : _pending
                ? _PendingView(what: _what)
                : _form(context),
          ),
        ),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final locked = _topicLocked();
    // Not a lazy list: an error has to be built to be announced and scrolled
    // to, wherever the form is scrolled when it arrives (audit F115).
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.args.boardTitle != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                'in ${widget.args.boardTitle}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_isEdit && widget.args.hasNonTextContent)
            const Padding(
              padding: EdgeInsets.only(bottom: AppSpacing.sm),
              child: ForumNoticeBanner(
                message:
                    "This post has formatting or an image the app can't show "
                    'here yet — saving will replace it with plain text.',
                icon: LucideIcons.triangleAlert,
              ),
            ),
          if (locked && !_lockedByServer)
            const Padding(
              padding: EdgeInsets.only(bottom: AppSpacing.sm),
              child: ForumNoticeBanner(
                message: _lockedNotice,
                icon: LucideIcons.lock,
              ),
            ),
          if (_isTopic) ...[
            TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(),
              ),
              textInputAction: TextInputAction.next,
              maxLength: 255,
              // Read-only while Post is in flight (audit F116): an edit made
              // now would not be in the request, and success drops it.
              readOnly: _submitting,
              // No onChanged — the `_titleController` listener registered in
              // initState rebuilds on every change, like the body field below.
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          if (_quote != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: _QuoteDraft(
                quote: _quote!,
                onRemove: _submitting
                    ? null
                    : () => setState(() => _quote = null),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: ForumRichTextToolbar(
              controller: _bodyController,
              enabled: !_submitting,
            ),
          ),
          // Above the field, not below it: a strip under a five-line field
          // would sit beneath the keyboard (todo 341 wave 4).
          ForumMentionSuggestions(
            controller: _bodyController,
            enabled: !_submitting,
          ),
          TextField(
            controller: _bodyController,
            decoration: InputDecoration(
              labelText: _isTopic
                  ? 'Body'
                  : (_isEdit ? 'Edit your post' : 'Your reply'),
              alignLabelWithHint: true,
              border: const OutlineInputBorder(),
            ),
            minLines: 5,
            maxLines: 12,
            readOnly: _submitting,
            // No onChanged here — the `_bodyController` listener registered in
            // initState covers both user-driven edits AND the rich-text
            // toolbar's programmatic `.value =` assignments (todo 314).
          ),
          ..._linkPreview(),
          if (_supportsImage) ...[
            const SizedBox(height: AppSpacing.sm),
            if (_attachedImage != null) ...[
              _AttachedImagePreview(
                image: _attachedImage!,
                alt: _altController.text.trim(),
                // Every input the request was built from (title, body,
                // toolbar, mentions, quote, photo, poll) is locked while a
                // submit is in flight (audit F116).
                onRemove: _submitting ? null : _removePhoto,
              ),
              const SizedBox(height: AppSpacing.sm),
              // Optional alt for this post (audit F118). Blank sends the bare
              // id, so a reused photo keeps the description it already has.
              TextField(
                key: const ValueKey('composer-photo-alt'),
                controller: _altController,
                decoration: const InputDecoration(
                  labelText: 'Describe this photo (optional)',
                  border: OutlineInputBorder(),
                ),
                // The server's cap (MAX_ALT_TEXT_LENGTH in sanitize.py).
                inputFormatters: [LengthLimitingTextInputFormatter(255)],
                readOnly: _submitting,
                onChanged: (_) => setState(() {}),
              ),
            ] else
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  OutlinedButton.icon(
                    onPressed: _uploadingImage || _submitting
                        ? null
                        : _addPhoto,
                    icon: _uploadingImage
                        ? const SizedBox(
                            height: 16,
                            width: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(LucideIcons.imagePlus),
                    label: Text(_uploadingImage ? 'Uploading…' : 'Add photo'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _uploadingImage || _submitting
                        ? null
                        : _chooseExistingPhoto,
                    icon: const Icon(LucideIcons.images),
                    label: const Text('Choose from your photos'),
                  ),
                ],
              ),
          ],
          if (_imageError != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _ComposerError(message: _imageError!),
          ],
          if (_supportsPoll) ...[
            const SizedBox(height: AppSpacing.sm),
            if (_poll == null)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _submitting
                      ? null
                      : () => setState(() => _poll = const ForumPollDraft()),
                  icon: const Icon(LucideIcons.chartColumn),
                  label: const Text('Add poll'),
                ),
              )
            else ...[
              PollDraftForm(
                initial: _poll!,
                pickCloseTime: widget.pickPollCloseTime,
                enabled: !_submitting,
                onChanged: (poll) => setState(() => _poll = poll),
                onRemove: () => setState(() => _poll = null),
              ),
              if (!_poll!.isValid)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    _poll!.hasDuplicateOptions
                        ? 'Each option must be different.'
                        : 'A poll needs a question and two options.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ],
          const SizedBox(height: AppSpacing.md),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: _ComposerError(message: _error!),
            ),
          if (_lockedByServer)
            const Padding(
              padding: EdgeInsets.only(bottom: AppSpacing.sm),
              child: _ComposerError(
                message: _lockedNotice,
                icon: LucideIcons.lock,
              ),
            ),
          FilledButton(
            onPressed: _canSubmit && !_submitting && !locked ? _submit : null,
            child: _submitting
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(_isEdit ? 'Save' : 'Post'),
          ),
        ],
      ),
    );
  }
}

/// An error shown beside the control it answers (audit 2026-11-24 F115): it
/// scrolls itself into view when it appears or changes, and the notice is a
/// live region, so it is announced too.
class _ComposerError extends StatefulWidget {
  const _ComposerError({
    required this.message,
    this.icon = LucideIcons.circleAlert,
  });

  final String message;
  final IconData icon;

  @override
  State<_ComposerError> createState() => _ComposerErrorState();
}

class _ComposerErrorState extends State<_ComposerError> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_ComposerError oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Centred, so the control below it (Post) stays on screen with it.
      if (mounted) Scrollable.ensureVisible(context, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) =>
      ForumNoticeBanner(message: widget.message, icon: widget.icon);
}

/// The pre-filled quote, read-only, in the same left-rule styling the body
/// renderer gives a `post_quote` block — the excerpt, then who wrote it —
/// so what the author sees is what the thread will show. The name is
/// display only: the server resolves the attribution from the post id
/// (todo 342). Removable (48dp target).
class _QuoteDraft extends StatelessWidget {
  const _QuoteDraft({required this.quote, required this.onRemove});

  final ForumQuoteDraft quote;

  /// Null disables Remove quote (while a submit is in flight).
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Semantics(
      container: true,
      label: 'Quoting ${quote.authorName}',
      child: Container(
        padding: const EdgeInsets.only(left: AppSpacing.md),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: theme.colorScheme.primary, width: 3),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    quote.text,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontStyle: FontStyle.italic,
                      color: muted,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '— ${quote.authorName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Remove quote',
              icon: const Icon(LucideIcons.x, size: 20),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

class _AttachedImagePreview extends StatelessWidget {
  const _AttachedImagePreview({
    required this.image,
    required this.alt,
    required this.onRemove,
  });

  final ForumImageBlock image;

  /// The description typed for this post; blank falls back to [image]'s own.
  final String alt;

  /// Null disables Remove photo (while a submit is in flight).
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.topRight,
      children: [
        Semantics(
          image: true,
          label: () {
            final described = alt.isNotEmpty ? alt : image.alt.trim();
            return described.isEmpty
                ? 'Attached photo'
                : 'Attached photo: $described';
          }(),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.rMd),
            child: CachedNetworkImage(
              imageUrl: image.url,
              height: 160,
              width: double.infinity,
              fit: BoxFit.cover,
              placeholder: (context, _) => const SizedBox(
                height: 160,
                child: Center(child: CircularProgressIndicator()),
              ),
              errorWidget: (context, _, _) => const SizedBox(
                height: 160,
                child: Center(child: Icon(LucideIcons.imageOff)),
              ),
            ),
          ),
        ),
        IconButton.filled(
          onPressed: onRemove,
          icon: const Icon(LucideIcons.x),
          tooltip: 'Remove photo',
        ),
      ],
    );
  }
}

class _PendingView extends StatelessWidget {
  const _PendingView({required this.what});
  final String what;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        ForumNoticeBanner(
          message:
              'Your $what was submitted and is awaiting moderation. It will '
              'appear once approved.',
        ),
        const SizedBox(height: AppSpacing.md),
        FilledButton(
          // Pop with no value (null), not `false`: this view is shared by
          // every mode, and reply/topic push the composer as `<bool>` while
          // edit pushes it as `<ForumPost>` (code review) — `null` is a
          // valid `T?` for any T, where a literal `false` is only valid for
          // the bool-typed routes and throws a type error against the
          // ForumPost-typed one. Every caller already treats a non-success
          // result as "nothing to apply" (`result == true` / `result is
          // ForumPost`), so `null` behaves identically to the old `false`
          // for every existing caller.
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

class _LoginPrompt extends StatelessWidget {
  const _LoginPrompt({required this.action});
  final String action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        'Log in to $action.',
        style: Theme.of(context).textTheme.bodyLarge,
        textAlign: TextAlign.center,
      ),
    );
  }
}
