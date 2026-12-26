import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../core/routing/app_router.dart';

/// Opens sign-in over this page and comes back to [from], a path in the app,
/// once signed in. Back, without signing in, returns here as it is.
///
/// Say where to return: a page opened with `push` is not the router's
/// location, so `dismissAfterAuth` cannot work it out. A [from] that
/// [returnAddressOf] refuses, such as a members-only page, is ignored.
Future<void> pushSignIn(BuildContext context, {required String from}) =>
    context.push<void>(signInLocation(AppRoutes.login, from: from));

/// [route] (sign-in or register) with the address to return to, if any.
String signInLocation(String route, {String? from}) => from == null
    ? route
    : Uri(path: route, queryParameters: {'from': from}).toString();

/// Where the sign-in or register screen around [context] returns to, or null
/// when it was opened without an address, with one [safeReturnAddress]
/// refuses, or with one no route matches (the error screen has no way back).
String? returnAddressOf(BuildContext context) {
  final from = safeReturnAddress(
    GoRouterState.of(context).uri.queryParameters['from'],
  );
  if (from == null) return null;
  final match = GoRouter.of(context).configuration.findMatch(Uri.parse(from));
  return match.isError ? null : from;
}

final _unsafeCharacters = RegExp(r'[\\\x00-\x1f\x7f-\x9f]');

/// [from] if it is a path in this app that a guest may open too, other than a
/// sign-in one, else null.
///
/// Members-only pages are refused because the account can arrive after the
/// sign-in screen has left: until then the router would answer such a page
/// with a new sign-in screen that nothing closes.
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
  // Parsing resolves `..`, so the path can differ from the text above.
  final parsed = Uri.tryParse(from)?.path;
  if (parsed == null || parsed.startsWith('//')) return null;
  final path = parsed.replaceFirst(RegExp(r'/+$'), '');
  const signInRoutes = {AppRoutes.login, AppRoutes.register};
  return signInRoutes.contains(path) || isProtectedPath(path) ? null : from;
}

/// Whether two locations open the same page, however each is encoded.
bool isSamePage(String a, String b) {
  final (first, second) = (Uri.parse(a), Uri.parse(b));
  return first.path == second.path &&
      mapEquals(first.queryParameters, second.queryParameters);
}
