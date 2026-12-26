import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'shown_event.g.dart';

/// A null date is one the page does not know yet.
typedef EventOnScreen = ({String slug, String? date});

/// The event and the date on screen, or null. Set by an event's page while it is
/// the one in view, so not while another page or another tab covers it.
@Riverpod(keepAlive: true)
class ShownEvent extends _$ShownEvent {
  Object? _page;
  Set<String> _insteadOf = const {};

  @override
  EventOnScreen? build() => null;

  /// [insteadOf] are the dates that [page] was asked for and that are gone.
  void show(
    Object page,
    EventOnScreen event, {
    Set<String> insteadOf = const {},
  }) {
    _page = page;
    _insteadOf = insteadOf;
    state = event;
  }

  /// Whether [event] is on screen, or what is there in its place. Without a
  /// date it is about the event, whichever date that shows.
  bool isShowing(EventOnScreen event) =>
      state?.slug == event.slug &&
      (event.date == null ||
          state?.date == event.date ||
          _insteadOf.contains(event.date));

  /// Does nothing once another page is in view.
  void hide(Object page) {
    if (!ref.mounted || !identical(page, _page)) return;
    _page = null;
    state = null;
  }
}
