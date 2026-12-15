import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../models/models.dart';
import '../providers/forum_providers.dart';
import '../widgets/topic_card.dart';
import '../widgets/forum_style.dart';
import 'package:plant_community_mobile/core/routing/main_shell.dart';

/// The viewer's bookmarked topics (todo 341), most recently bookmarked
/// first, cursor-paginated with a "Load more" footer. Auth-only route —
/// the backend 401s an anonymous request.
class ForumBookmarksScreen extends ConsumerWidget {
  const ForumBookmarksScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keyed on who reads it (see [forumViewerProvider], audit F89).
    final feed = bookmarksFeedProvider(ref.watch(forumViewerProvider));
    final feedAsync = ref.watch(feed);

    return Scaffold(
      appBar: AppBar(title: const Text('Bookmarks')),
      body: SafeArea(
        child: RefreshIndicator(
          // The screen's OWN feed — a pull-to-refresh is the one place a
          // reset to page 1 is what the user asked for.
          // Awaits the refetch so the spinner stays up until it lands
          // (audit F20), as the conversations screen does.
          onRefresh: () async {
            ref.invalidate(feed);
            try {
              await ref.read(feed.future);
            } catch (_) {
              // The provider holds the error and the `error` branch renders
              // Retry; the rejected future must not escape RefreshIndicator.
            }
          },
          child: feedAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => _ErrorRetry(
              message: 'Could not load your bookmarks.',
              onRetry: () => ref.invalidate(feed),
            ),
            data: (paged) => _BookmarksList(
              paged: paged,
              onOpenTopic: (topic) => context.pushNamed(
                'forumTopic',
                pathParameters: {'id': '${topic.id}'},
                extra: topic.title,
              ),
              onLoadMore: () => ref.read(feed.notifier).loadMore(),
            ),
          ),
        ),
      ),
    );
  }
}

class _BookmarksList extends StatelessWidget {
  const _BookmarksList({
    required this.paged,
    required this.onOpenTopic,
    required this.onLoadMore,
  });

  final PagedList<ForumTopicListItem> paged;
  final void Function(ForumTopicListItem topic) onOpenTopic;
  final Future<void> Function() onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (paged.items.isEmpty) {
      return ListView(
        children: const [
          ForumEmptyState(
            icon: LucideIcons.bookmark,
            title: 'No bookmarks yet.',
            body: 'Tap the bookmark icon on a topic to save it here.',
          ),
        ],
      );
    }
    return ListView.separated(
      padding:
          const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.md,
            AppSpacing.xl3,
          ) +
          MainShell.fabClearanceOf(context),
      itemCount: paged.items.length + (paged.hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
      itemBuilder: (context, index) {
        if (index >= paged.items.length) {
          return _LoadMoreButton(
            isLoading: paged.isLoadingMore,
            onLoadMore: onLoadMore,
          );
        }
        final topic = paged.items[index];
        return TopicCard(
          topic: topic,
          onTap: () => onOpenTopic(topic),
          onAuthorTap: () => context.pushNamed(
            'forumUserProfile',
            pathParameters: {'username': topic.author.username},
          ),
        );
      },
    );
  }
}

class _LoadMoreButton extends StatelessWidget {
  const _LoadMoreButton({required this.isLoading, required this.onLoadMore});
  final bool isLoading;
  final Future<void> Function() onLoadMore;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Center(
        child: isLoading
            ? const CircularProgressIndicator()
            : OutlinedButton(
                onPressed: () async {
                  try {
                    await onLoadMore();
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Could not load more.')),
                      );
                    }
                  }
                },
                child: const Text('Load more'),
              ),
      ),
    );
  }
}

class _ErrorRetry extends StatelessWidget {
  const _ErrorRetry({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}
