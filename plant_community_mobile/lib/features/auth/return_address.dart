import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../core/routing/app_router.dart';

/// Opens sign-in over this page and comes back to [from], a path in the app,
/// once signed in. Back, without signing in, returns here as it is.
///
/// Say where to return: a page opened with `push` is not the router's
/// location, so `dismissAfterAuth` cannot work it out.
Future<void> pushSignIn(BuildContext context, {required String from}) =>
    context.push<void>(signInLocation(AppRoutes.login, from: from));

/// [route] (sign-in or register) with the address to return to, if any.
String signInLocation(String route, {String? from}) => from == null
    ? route
    : Uri(path: route, queryParameters: {'from': from}).toString();

/// Where the sign-in or register screen around [context] returns to, or null
/// when it was opened without an address or with one that is refused.
String? returnAddressOf(BuildContext context) =>
    safeReturnAddress(GoRouterState.of(context).uri.queryParameters['from']);

final _unsafeCharacters = RegExp(r'[\\\x00-\x1f\x7f-\x9f]');

/// [from] if it is a page of this app other than a sign-in one, else null.
///
/// Links can carry the address, so it is untrusted. It is checked as given
/// and again decoded, which is how the router matches it.
String? safeReturnAddress(String? from) {
  if (from == null) return null;
  final String decoded;
  try {
    decoded = Uri.decodeComponent(from);
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
  for (final text in [from, decoded]) {
    if (!text.startsWith('/') ||
        text.startsWith('//') ||
        _unsafeCharacters.hasMatch(text)) {
      return null;
    }
  }
  final path = Uri.tryParse(from)?.path.replaceFirst(RegExp(r'/+$'), '');
  const signInRoutes = {AppRoutes.login, AppRoutes.register};
  return path == null || signInRoutes.contains(path) ? null : from;
}

/// Whether two locations open the same page, however each is encoded.
bool isSamePage(String a, String b) {
  final (first, second) = (Uri.parse(a), Uri.parse(b));
  return first.path == second.path &&
      mapEquals(first.queryParameters, second.queryParameters);
}
