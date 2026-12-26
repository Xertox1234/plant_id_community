import 'package:flutter/widgets.dart';

/// Keeps the routes of the root navigator, which does not give them out: its
/// pages, and the dialogs and sheets between them, that no router knows of.
class RootRoutes extends NavigatorObserver {
  final List<Route<dynamic>> _routes = [];

  /// Those on [navigator] now, from the bottom up. The router tells of the tabs'
  /// own navigators here too.
  static List<Route<dynamic>>? of(NavigatorState navigator) {
    final observer = navigator.widget.observers
        .whereType<RootRoutes>()
        .firstOrNull;
    return observer?._routes
        .where((route) => route.isActive && route.navigator == navigator)
        .toList();
  }

  void _add(Route<dynamic> route, Route<dynamic>? below) =>
      _routes.insert(below == null ? 0 : _routes.indexOf(below) + 1, route);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _add(route, previousRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _routes.remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _routes.remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final at = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (at >= 0) _routes.removeAt(at);
    if (newRoute == null) return;
    _routes.insert(at < 0 ? _routes.length : at, newRoute);
  }
}
