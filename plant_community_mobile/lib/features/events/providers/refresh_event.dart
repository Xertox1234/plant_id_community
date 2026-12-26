import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import 'events_providers.dart';
import 'shown_event.dart';

/// Reads again what an event push is about. [isOpening] is for a page of the
/// event about to be opened: it is read at that date then, so that the page can
/// wait for the same answer.
typedef RefreshEvent = void Function(EventOnScreen event, {bool isOpening});

/// Reads an event, who is attending it and the list again, where a page has
/// them: it creates none of them. What is on screen stays meanwhile, and also if
/// that fails.
final refreshEventProvider = Provider<RefreshEvent>(
  (ref) =>
      (event, {isOpening = false}) => _refresh(ref, event, isOpening),
);

void _refresh(Ref ref, EventOnScreen event, bool isOpening) {
  final slug = event.slug;
  final viewer = ref.read(forumViewerProvider);
  final detail = eventDetailProvider(slug, viewer);
  if (ref.read(detail.exists)) {
    final rows = ref.read(detail).value;
    final notifier = ref.read(detail.notifier);
    final shown = ref.read(shownEventProvider);
    // The date on the page, not the push's: the page would not follow.
    (isOpening
            ? notifier.refresh(event.date)
            : shown?.slug == slug
            ? notifier.refresh(shown!.date)
            : notifier.refreshAsAsked())
        .ignore();
    // Those that exist are of a date that a page shows, in view or under others.
    for (final date in {
      for (final row in [
        ?rows?.nextDate,
        ...?rows?.upcomingDates,
        ...?rows?.pastDates,
      ])
        row.uuid,
    }) {
      if (viewer == null) break;
      final attendees = eventAttendeesProvider(slug, date, viewer);
      if (ref.read(attendees.exists)) {
        ref.read(attendees.notifier).refresh().ignore();
      }
    }
  }
  if (!ref.read(eventsFilterProvider.exists)) return;
  final list = eventsListProvider(ref.read(eventsFilterProvider), viewer);
  if (ref.read(list.exists)) ref.read(list.notifier).refresh().ignore();
}
