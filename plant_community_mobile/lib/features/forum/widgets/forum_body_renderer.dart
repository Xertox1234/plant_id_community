import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../models/models.dart';
import 'author_identity.dart';
import 'forum_html_text.dart';
import 'link_preview_card_view.dart';

/// The block types that render as a card (todo 429). Runs of 2+ consecutive
/// cards collapse to one full card plus compact rows. The web mirror is
/// `CARD_BLOCK_TYPES`. A new card type joins by an entry here AND an arm in
/// [isForumCardBlock] (its URL) and in `_CompactCardRow` (its row content);
/// the set is the gate both consult first.
const Set<Type> forumCardBlockTypes = {EmbedBlock, LinkPreviewBlock};

/// A compact row's thumbnail, and the row's minimum height (a 48 dp tap
/// target) — one set of numbers for the tile, the image and the row.
const Size _rowThumbSize = Size(72, 48);
const double _rowMinHeight = 48;

/// Whether [block] is a card that can join a run: a card type with a usable
/// http(s) URL, the same test the web's `isCardBlock` makes. A blank or
/// URL-less embed (the "unavailable" placeholder) and a link card with no
/// usable address never join a run, so a row always has somewhere to go. A
/// link card asks [linkPreviewDisplay], the derivation its card and row
/// render from (todo 453), so "joins a run" is exactly "renders something".
bool isForumCardBlock(ForumBodyBlock block) {
  if (!forumCardBlockTypes.contains(block.runtimeType)) return false;
  return switch (block) {
    EmbedBlock(:final url) => linkPreviewShortAddress(url) != null,
    LinkPreviewBlock card => linkPreviewDisplay(card) != null,
    _ => false,
  };
}

/// Renders a parsed forum body (list of [ForumBodyBlock]) with block parity to
/// the web `StreamFieldRenderer`: heading, paragraph (HTML), quote, post
/// quote, code, image, video embed, link card, plus graceful fallbacks for
/// deleted images and unknown block types.
class ForumBodyRenderer extends StatelessWidget {
  const ForumBodyRenderer(
    this.blocks, {
    super.key,
    this.onOpenLink,
    this.currentTopicId,
  });

  final List<ForumBodyBlock> blocks;
  final void Function(String href)? onOpenLink;

  /// The topic this body is being read in, when the surface knows it (the
  /// thread, its edit-history sheet). A `post_quote` of a post in the SAME
  /// topic then drops its "in topic" link — pushing the route the viewer is
  /// already on would stack a duplicate thread screen.
  final int? currentTopicId;

  @override
  Widget build(BuildContext context) {
    if (blocks.isEmpty) return const SizedBox.shrink();
    final children = <Widget>[];
    final card = [for (final block in blocks) isForumCardBlock(block)];
    // Untitled videos that would share a name in this body each get an
    // ordinal, read by the full card and the compact row alike (todo 563).
    final ordinals = untitledEmbedOrdinals(blocks);
    for (var i = 0; i < blocks.length; i++) {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: AppSpacing.sm));
      }
      // A run of 2+ consecutive cards (todo 429): the first keeps its full
      // card, each one after it becomes a compact row.
      var end = i;
      while (card[i] && end + 1 < blocks.length && card[end + 1]) {
        end++;
      }
      children.add(_block(context, blocks[i], ordinals[i]));
      for (var j = i + 1; j <= end; j++) {
        children
          ..add(const SizedBox(height: AppSpacing.xs))
          ..add(
            _CompactCardRow(
              block: blocks[j],
              onOpenLink: onOpenLink,
              embedOrdinal: ordinals[j],
            ),
          );
      }
      i = end;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _block(
    BuildContext context,
    ForumBodyBlock block, [
    int? embedOrdinal,
  ]) {
    final theme = Theme.of(context);
    return switch (block) {
      HeadingBlock(:final text) => Text(
        text,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      ParagraphBlock(:final html) => ForumHtmlText(
        html,
        onOpenLink: onOpenLink,
      ),
      QuoteBlock(:final text) => _Quote(text: text),
      PostQuoteBlock quote => _PostQuote(
        quote: quote,
        currentTopicId: currentTopicId,
      ),
      CodeBlock(:final code, :final language) => _Code(
        code: code,
        language: language,
      ),
      ForumImageBlock(:final url, :final alt, :final width, :final height) =>
        _Image(url: url, alt: alt, width: width, height: height),
      EmbedBlock(
        :final url,
        :final providerName,
        :final title,
        :final thumbnailUrl,
      ) =>
        _EmbedCard(
          url: url,
          providerName: providerName,
          title: title,
          thumbnailUrl: thumbnailUrl,
          ordinal: embedOrdinal,
          onOpenLink: onOpenLink,
        ),
      LinkPreviewBlock card => LinkPreviewCardView(
        card: card,
        onOpenLink: onOpenLink,
      ),
      DeletedImageBlock() => _Placeholder(
        icon: LucideIcons.imageOff,
        label: 'Image unavailable',
      ),
      UnknownBlock(:final type) => _Placeholder(
        icon: LucideIcons.circleHelp,
        label: 'Unsupported content ($type)',
      ),
    };
  }
}

class _Quote extends StatelessWidget {
  const _Quote({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.only(left: AppSpacing.md),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: theme.colorScheme.primary, width: 3),
        ),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontStyle: FontStyle.italic,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A quote OF A SPECIFIC POST (todo 342): the excerpt, then who wrote it
/// and an "in topic" link to the quoted post. The text is plain by
/// contract (the server never sanitizes it; consumers escape at render)
/// and `Text` is exactly that — never a markup renderer. When the quoted
/// post is gone (`available: false`) the excerpt still renders, under a
/// muted notice instead of an attribution. An available quote whose
/// envelope nonetheless lacks the author or topic (defensive — the contract
/// sends both) renders the excerpt with whatever attribution it has and
/// never the "gone" notice.
///
/// The link navigates from here, not through a per-screen callback: every
/// surface that renders a body (thread, edit history, …) gets the same deep
/// link with no plumbing, and `forumTopic` already takes a `postId` to
/// scroll to — the same route a notification tap uses. It is dropped when
/// the quoted post lives in [currentTopicId] — the viewer is already there.
///
/// Stateful only for the blocked/muted reveal: a quote of an author the
/// viewer blocked or muted renders COLLAPSED (never hidden — the reply
/// around it still reads as a reply) until "Show anyway", the same local,
/// no-refetch reveal a blocked post gets in `PostCard`.
class _PostQuote extends StatefulWidget {
  const _PostQuote({required this.quote, this.currentTopicId});
  final PostQuoteBlock quote;
  final int? currentTopicId;

  @override
  State<_PostQuote> createState() => _PostQuoteState();
}

class _PostQuoteState extends State<_PostQuote> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final quote = widget.quote;
    final author = quote.author;
    final collapsed = (quote.isBlocked || quote.isMuted) && !_revealed;
    return Semantics(
      container: true,
      // Collapsed, the author stays unnamed for screen readers too.
      label: collapsed
          ? 'Quote from a member'
          : 'Quote from ${author?.name ?? 'a member'}',
      child: _QuoteRule(
        child: collapsed
            ? _CollapsedQuoteNotice(
                blocked: quote.isBlocked,
                onReveal: () => setState(() => _revealed = true),
              )
            : _PostQuoteBody(
                quote: quote,
                currentTopicId: widget.currentTopicId,
              ),
      ),
    );
  }
}

/// The left primary rule every quote shape shares.
class _QuoteRule extends StatelessWidget {
  const _QuoteRule({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: AppSpacing.md),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: Theme.of(context).colorScheme.primary,
            width: 3,
          ),
        ),
      ),
      child: child,
    );
  }
}

/// One-line notice for a quote of a blocked/muted author — the same icon,
/// wording shape and "Show anyway" reveal as `PostCard`'s blocked
/// placeholder. Blocked wins when both flags are set (the stronger
/// relation). The excerpt is NOT in the tree until revealed.
class _CollapsedQuoteNotice extends StatelessWidget {
  const _CollapsedQuoteNotice({required this.blocked, required this.onReveal});
  final bool blocked;
  final VoidCallback onReveal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Row(
      children: [
        Icon(
          blocked ? LucideIcons.ban : LucideIcons.volumeX,
          size: 16,
          color: muted,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            blocked
                ? 'Quote from a member you blocked.'
                : 'Quote from a member you muted.',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
        TextButton(onPressed: onReveal, child: const Text('Show anyway')),
      ],
    );
  }
}

class _PostQuoteBody extends StatelessWidget {
  const _PostQuoteBody({required this.quote, this.currentTopicId});
  final PostQuoteBlock quote;
  final int? currentTopicId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final author = quote.author;
    final topicId = quote.topicId;
    final postId = quote.postId;
    final linked = topicId != null && topicId != currentTopicId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          quote.text,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontStyle: FontStyle.italic,
            color: muted,
          ),
        ),
        if (!quote.available) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Quoted post is no longer available',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ] else if (author != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AuthorAvatar(author: author, radius: 10),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  author.name,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (linked)
                TextButton(
                  onPressed: () => context.pushNamed(
                    'forumTopic',
                    pathParameters: {'id': '$topicId'},
                    queryParameters: postId == null
                        ? const <String, String>{}
                        : {'postId': '$postId'},
                  ),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    textStyle: theme.textTheme.bodySmall,
                  ),
                  child: const Text('in topic'),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Code extends StatelessWidget {
  const _Code({required this.code, required this.language});
  final String code;
  final String language;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (language.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Text(
                language,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(
              code,
              // The bundled mono face, not the platform 'monospace': the app bundles the
              // design system's mono face and the web sets `font-mono` here.
              style: AppTypography.bodySm.copyWith(
                fontFamily: AppTypography.mono.fontFamily,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Image extends StatelessWidget {
  const _Image({required this.url, required this.alt, this.width, this.height});
  final String url;
  final String alt;
  final int? width;
  final int? height;

  @override
  Widget build(BuildContext context) {
    final w = width;
    final h = height;
    Widget image = CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      placeholder: (context, _) => const SizedBox(
        height: 120,
        child: Center(child: CircularProgressIndicator()),
      ),
      errorWidget: (context, _, _) => const _Placeholder(
        icon: LucideIcons.imageOff,
        label: 'Image unavailable',
      ),
    );
    // Known dimensions reserve the image's shape before it loads, so the
    // thread does not jump when it arrives.
    if (w != null && h != null && w > 0 && h > 0) {
      image = AspectRatio(aspectRatio: w / h, child: image);
    }
    return Semantics(
      label: alt.isNotEmpty ? alt : null,
      image: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
        child: image,
      ),
    );
  }
}

/// A video embed as a thumbnail card (todo 344): provider, title and the
/// link — never an inline player or provider HTML. Tapping hands the URL to
/// the same [onOpenLink] the paragraph links use (the thread screen opens it
/// in the in-app browser, todo 424). A blank
/// envelope (no url, no title) renders the unavailable placeholder, like a
/// deleted image, rather than an empty card. Its spoken label is its text,
/// "title, Watch on PROVIDER" (owner decision, todo 453). That matches only
/// the web's no-player FALLBACK card, which takes its name from the same
/// text; a web video with a player is an iframe titled by the title alone,
/// and a web fallback card with no provider reads "title Open link" where
/// this card says the title alone (todo 505). An untitled video is titled by
/// its SHORT address ([_embedTitle]), the name its compact row uses, never
/// the full URL (owner decision, todo 518), with an [ordinal] when another
/// untitled video in the body shares it (todo 563). With no provider, the
/// second line reads "Open link", as the web's fallback card does (owner
/// decision 2026-10-10, todo 563); it is visible only, never spoken. An
/// untitled card shows no full URL anywhere, so it keeps the link card's
/// affordances: a long-press sheet with the full address and "Copy link",
/// and the same two custom semantics actions (todo 563).
class _EmbedCard extends StatelessWidget {
  const _EmbedCard({
    required this.url,
    required this.providerName,
    required this.title,
    required this.thumbnailUrl,
    this.ordinal,
    this.onOpenLink,
  });
  final String url;
  final String providerName;
  final String title;
  final String thumbnailUrl;
  final int? ordinal;
  final void Function(String href)? onOpenLink;

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty && title.isEmpty) {
      return const _Placeholder(
        icon: LucideIcons.videoOff,
        label: 'Video unavailable',
      );
    }
    final theme = Theme.of(context);
    final label = _embedTitle(url, title, ordinal);
    final fallbackIcon = Icon(
      LucideIcons.circlePlay,
      size: 32,
      color: theme.colorScheme.onSurfaceVariant,
    );
    final onOpenLink = this.onOpenLink;
    final onTap = onOpenLink == null || url.isEmpty
        ? null
        : () => onOpenLink(url);
    // Only an untitled card with a real link: a titled card names itself,
    // and a non-http(s) "URL" is already shown raw as its title.
    final showsAddress = title.isEmpty && linkPreviewShortAddress(url) != null;
    void showAddress() => showForumLinkAddressSheet(context, url);
    return Semantics(
      label: providerName.isNotEmpty ? '$label, Watch on $providerName' : label,
      button: onTap != null,
      // excludeSemantics drops the InkWell's own tap action, so the node
      // must carry it or a screen reader's double-tap does nothing.
      onTap: onTap,
      onLongPress: showsAddress ? showAddress : null,
      customSemanticsActions: showsAddress
          ? {
              const CustomSemanticsAction(label: 'Show full address'):
                  showAddress,
              const CustomSemanticsAction(label: 'Copy link'): () =>
                  copyForumLink(context, url),
            }
          : null,
      // The composed label already says everything the two Text children
      // say; without this a screen reader announces the title twice.
      excludeSemantics: true,
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppSpacing.rXs),
          onTap: onTap,
          onLongPress: showsAddress ? showAddress : null,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: Row(
              children: [
                if (thumbnailUrl.isNotEmpty)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpacing.rXs),
                    child: SizedBox(
                      width: 96,
                      height: 54,
                      child: CachedNetworkImage(
                        imageUrl: thumbnailUrl,
                        fit: BoxFit.cover,
                        // Decode at the size drawn, not the size sent.
                        memCacheWidth:
                            (96 * MediaQuery.devicePixelRatioOf(context))
                                .round(),
                        placeholder: (context, _) => ColoredBox(
                          color: theme.colorScheme.surfaceContainerHigh,
                        ),
                        errorWidget: (context, _, _) => fallbackIcon,
                      ),
                    ),
                  )
                else
                  fallbackIcon,
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                      Text(
                        providerName.isNotEmpty
                            ? 'Watch on $providerName'
                            : 'Open link',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A card after the first in a run (todo 429): a small thumbnail beside the
/// title and a second line (a video's provider, a link's short address), on
/// the card's surface. Its own semantics node, labelled like the web's row
/// (todo 453): "title, second line", or the title alone when there is no
/// second line. Its tap does what the full card's tap does: hand the URL
/// to [onOpenLink]. A link row keeps the full card's long-press sheet and
/// "Show full address" / "Copy link" actions. At least [_rowMinHeight] tall.
class _CompactCardRow extends StatelessWidget {
  const _CompactCardRow({
    required this.block,
    this.onOpenLink,
    this.embedOrdinal,
  });
  final ForumBodyBlock block;
  final void Function(String href)? onOpenLink;

  /// An untitled video's ordinal in its body, when its name collides (todo
  /// 563).
  final int? embedOrdinal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // A link row's second line is the SHORT ADDRESS from the URL, never the
    // page's own siteName, so a row cannot claim a site it does not link to
    // (the todo 428 rule for the full card). Its title, second line AND
    // label come from the full card's own [linkPreviewDisplay], never
    // re-derived here (todo 505). Labels match the web's rows (todo 453).
    final (
      url,
      title,
      detail,
      label,
      thumbnail,
      fallbackIcon,
    ) = switch (block) {
      EmbedBlock e => _embedRow(e, embedOrdinal),
      LinkPreviewBlock c => switch (linkPreviewDisplay(c)) {
        // Never the raw URL: callers only pass usable cards, and a row
        // with no display renders nothing (see the guard below).
        final d? => (
          d.href,
          d.title,
          d.detail,
          d.label,
          d.imageUrl,
          LucideIcons.link,
        ),
        null => ('', '', '', '', '', LucideIcons.link),
      },
      _ => ('', '', '', '', '', LucideIcons.circleHelp),
    };
    if (url.isEmpty || linkPreviewShortAddress(url) == null) {
      return const SizedBox.shrink();
    }
    final isLink = block is LinkPreviewBlock;
    final onOpenLink = this.onOpenLink;
    final onTap = onOpenLink == null || url.isEmpty
        ? null
        : () => onOpenLink(url);
    void showAddress() => showForumLinkAddressSheet(context, url);
    final tile = SizedBox.fromSize(
      size: _rowThumbSize,
      child: ColoredBox(
        color: theme.colorScheme.surfaceContainerHigh,
        child: Icon(
          fallbackIcon,
          size: 20,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
    return Semantics(
      label: label,
      button: onTap != null,
      onTap: onTap,
      onLongPress: isLink ? showAddress : null,
      customSemanticsActions: isLink
          ? {
              const CustomSemanticsAction(label: 'Show full address'):
                  showAddress,
              const CustomSemanticsAction(label: 'Copy link'): () =>
                  copyForumLink(context, url),
            }
          : null,
      // One node per row, never merged: the label says what the Texts say.
      excludeSemantics: true,
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: isLink ? showAddress : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _rowMinHeight),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.xs),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpacing.rXs),
                    child: thumbnail.isEmpty
                        ? tile
                        : SizedBox.fromSize(
                            size: _rowThumbSize,
                            child: CachedNetworkImage(
                              imageUrl: thumbnail,
                              fit: BoxFit.cover,
                              // Decode at the size drawn. By height: video
                              // and link images are wider than this slot,
                              // so cover fills it by height.
                              memCacheHeight:
                                  (_rowThumbSize.height *
                                          MediaQuery.devicePixelRatioOf(
                                            context,
                                          ))
                                      .round(),
                              placeholder: (context, _) => tile,
                              errorWidget: (context, _, _) => tile,
                            ),
                          ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                        if (detail.isNotEmpty)
                          Text(
                            detail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A video row's URL, title, second line, label, thumbnail and icon, the
/// web's `CompactCardRow` rule (its `embedDisplay`): "title, provider", or
/// the title alone. The title is [_embedTitle], the full card's too.
(String, String, String, String, String, IconData) _embedRow(
  EmbedBlock e, [
  int? ordinal,
]) {
  final title = _embedTitle(e.url, e.title, ordinal);
  final provider = e.providerName;
  return (
    e.url,
    title,
    provider,
    provider.isEmpty ? title : '$title, $provider',
    e.thumbnailUrl,
    LucideIcons.circlePlay,
  );
}

/// What a video is called on its full card AND its compact row (todos 505,
/// 518): its title or, for an untitled video, its SHORT address, never the
/// full URL a screen reader would spell out (the todo 428 rule). The raw URL
/// only when it is not an http(s) link, which never joins a run, so only a
/// full card can show it. With an [ordinal] (two untitled videos in one body
/// would share the name, [untitledEmbedOrdinals]) it reads
/// "https://youtu.be/… (2)". [_embedTitle] and [_embedRow] together are the
/// twin of the web's `embedDisplay` (web/src/components/forum/embedDisplay.ts):
/// this gives its `title`, [_embedRow] its `detail` and `label`.
String _embedTitle(String url, String title, [int? ordinal]) {
  if (title.isNotEmpty) return title;
  final base = _untitledName(url);
  return ordinal == null ? base : '$base ($ordinal)';
}

/// An untitled video's base name: its short address, else its raw URL.
String _untitledName(String url) => linkPreviewShortAddress(url) ?? url;

/// The ordinal each untitled video carries in one body, keyed by its index in
/// [blocks] (todo 563, owner decision 2026-10-11). Two untitled videos on one
/// host share a short address, so a screen reader could not tell their cards
/// apart. Only names that collide get one, numbered 1, 2, … in body order; a
/// lone untitled video keeps its bare short address. The scope is one body
/// (one renderer), never the screen: two posts on one thread can still share
/// a name. The web twin is `untitledEmbedOrdinals` (`embedDisplay.ts`).
@visibleForTesting
Map<int, int> untitledEmbedOrdinals(List<ForumBodyBlock> blocks) {
  final byName = <String, List<int>>{};
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    if (block is! EmbedBlock || block.title.isNotEmpty) continue;
    final name = _untitledName(block.url);
    if (name.isEmpty) continue;
    (byName[name] ??= []).add(i);
  }
  return {
    for (final indexes in byName.values)
      if (indexes.length > 1)
        for (var n = 0; n < indexes.length; n++) indexes[n]: n + 1,
  };
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
