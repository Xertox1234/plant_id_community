import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/canopy_palette.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../../blog/models/blog_post.dart';
import '../../blog/services/blog_api.dart';
import '../../forum/models/forum_home.dart';
import '../home_motion.dart';
import '../home_providers.dart';
import 'home_section_heading.dart';

/// "Worth reading": the newest post, one forum thread, and two links that
/// are always there. A feed that fails or is empty leaves its card out, with
/// no error text: this is reading matter, not something to fix.
class ReadingSection extends ConsumerWidget {
  const ReadingSection({super.key});

  static const postKey = Key('home-reading-post');
  static const threadKey = Key('home-reading-thread');
  static const careListKey = Key('home-link-care-list');
  static const careKey = Key('home-link-care');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    // `.value`, not `.asData`: a card stays up while its feed reloads.
    final post = ref.watch(homeLatestPostProvider).value;
    final thread = ref.watch(homeThreadProvider).value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HomeSectionHeading(
          'Worth reading',
          trailing: TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 44),
              padding: EdgeInsets.zero,
              textStyle: AppTypography.buttonSm.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
            onPressed: () => context.push(AppRoutes.blog),
            child: const Text('All posts'),
          ),
        ),
        if (post != null) ...[
          // Half: the heading's "All posts" button is already 44 tall.
          SizedBox(height: ext.gapY / 2),
          _PostCard(
            post: post,
            // Read only when a cover has to be resolved.
            mediaUrl: (url) => ref.read(blogApiProvider).mediaUrl(url),
          ),
        ],
        if (thread != null) ...[
          SizedBox(height: ext.gapY),
          _ThreadCard(topic: thread),
        ],
        // A full gap: the links below are tools, not reading.
        SizedBox(height: ext.gapY * 2),
        HomeRaised(
          radius: homeRadiusLg,
          child: Material(
            color: homeCard(context),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(homeRadiusLg),
              side: BorderSide(color: homeLine(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _LinkRow(
                  inset: 16,
                  key: careListKey,
                  icon: LucideIcons.calendarCheck,
                  label: 'Care list',
                  onTap: () => context.push(AppRoutes.careList),
                ),
                Divider(
                  height: 1,
                  thickness: 1,
                  indent: 16,
                  endIndent: 16,
                  color: homeLine(context),
                ),
                _LinkRow(
                  inset: 16,
                  key: careKey,
                  icon: LucideIcons.bookOpen,
                  label: 'Look up care for any plant',
                  onTap: () => context.push(AppRoutes.care),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _PostCard extends StatelessWidget {
  const _PostCard({required this.post, required this.mediaUrl});

  final BlogPostSummary post;
  final String Function(String url) mediaUrl;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final thumb = post.thumbnail;
    final minutes = post.readingTime;
    const blank = _CoverBlank();
    return HomeRaised(
      radius: homeRadiusLg,
      child: Material(
        key: ReadingSection.postKey,
        color: homeCard(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(homeRadiusLg),
          side: BorderSide(color: homeLine(context)),
        ),
        child: InkWell(
          onTap: () => context.pushNamed(
            'blogPost',
            pathParameters: {'slug': post.slug},
            extra: post.title,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // A post with no cover is a text card: an empty box in the
              // cover's place says nothing.
              if (thumb != null)
                AspectRatio(
                  aspectRatio: 16 / 10,
                  // Decorative: the title under it names the post.
                  child: ExcludeSemantics(
                    child: CachedNetworkImage(
                      imageUrl: mediaUrl(thumb.url),
                      fit: BoxFit.cover,
                      placeholder: (_, _) => blank,
                      errorWidget: (_, _, _) => blank,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // The same eyebrow slot the thread card uses for its
                    // board.
                    Text(
                      'From the blog',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.meta.copyWith(color: ext.ink2),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      post.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyLg.copyWith(
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    if (minutes != null && minutes > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '$minutes min read',
                          style: AppTypography.meta.copyWith(color: ext.ink2),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What shows while a cover loads, or when it fails to.
class _CoverBlank extends StatelessWidget {
  const _CoverBlank();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: CanopyTileTone.sage.colors,
      ),
    ),
    child: const Center(child: CanopyTile(icon: LucideIcons.newspaper)),
  );
}

class _ThreadCard extends StatelessWidget {
  const _ThreadCard({required this.topic});

  final ForumRecentTopic topic;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final replies = topic.replyCount;
    return HomeRaised(
      radius: homeRadiusLg,
      child: Material(
        key: ReadingSection.threadKey,
        color: homeCard(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(homeRadiusLg),
          side: BorderSide(color: homeLine(context)),
        ),
        child: InkWell(
          onTap: () => context.pushNamed(
            'forumTopic',
            pathParameters: {'id': '${topic.id}'},
            extra: topic.title,
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  topic.board.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.meta.copyWith(color: ext.ink2),
                ),
                const SizedBox(height: 4),
                Text(
                  topic.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodyLg.copyWith(
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.messageCircle,
                          size: 14,
                          color: ext.ink2,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          replies == 1 ? '1 reply' : '$replies replies',
                          style: AppTypography.meta.copyWith(color: ext.ink2),
                        ),
                      ],
                    ),
                    if (topic.isSolved)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.circleCheck,
                            size: 14,
                            color: ext.statusOk,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Solved',
                            style: AppTypography.meta.copyWith(
                              color: cs.onSurface,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.inset = 0,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// Side padding, for a row that sits on a card.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: inset),
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Icon(
                icon,
                size: homeIconSize(context, 18),
                color: Theme.of(context).colorScheme.tertiary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: AppTypography.uiLabel.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 18, color: ext.ink3),
            ],
          ),
        ),
      ),
    );
  }
}
