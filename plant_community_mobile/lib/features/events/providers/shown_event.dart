import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'shown_event.g.dart';

/// A null date is one the page does not know yet.
typedef EventOnScreen = ({String slug, String? date});

/// The event and the date on screen, or null. Set by an event's page while it is
/// the one in view, so not while another page or another tab covers it.
@Riverpod(keepAlive: true)
class ShownEvent extends _$ShownEvent {
  Object? _page;

  @override
  EventOnScreen? build() => null;

  void show(Object page, EventOnScreen event) {
    _page = page;
    state = event;
  }

  /// Does nothing once another page is in view.
  void hide(Object page) {
    if (!ref.mounted || !identical(page, _page)) return;
    _page = null;
    state = null;
  }
}
