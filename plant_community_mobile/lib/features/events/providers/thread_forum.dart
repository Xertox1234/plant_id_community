import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../forum/providers/forum_providers.dart';

/// Has what the forum shows of its topics read again, now that an event of
/// [viewer]'s has one in [forum], a forum's slug: the forum's own list, the
/// counts, and the recent activity. Nothing waits for it: what is not on screen
/// is read when it next is.
void refreshForumOfThread(Ref ref, {required String forum, String? viewer}) {
  ref
    ..invalidate(boardTopicsProvider(forum, viewer))
    ..invalidate(categoriesProvider(viewer))
    ..invalidate(homeRecentTopicsProvider(viewer))
    ..invalidate(communityStatsProvider);
}
