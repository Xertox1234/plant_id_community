/// The web addresses on the event form: how one is sent, and what is wrong with
/// it. Ported from web/src/utils/eventForm.ts.
library;

const _maxLink = 500;

final _scheme = RegExp(r'^[a-z][a-z\d+.-]*://', caseSensitive: false);

/// A web address as typed, "example.com" too, in the form the server takes.
String webAddress(String typed) {
  final url = typed.trim();
  return url.isEmpty || _scheme.hasMatch(url) ? url : 'https://$url';
}

/// An http(s) address with a host, no sign-in details and no spaces. Written
/// out, since [Uri] escapes what a browser and the server refuse.
final _link = RegExp(
  r'^https?://'
  r'(?:[^\s/\\?#@:%<>\[\]^|]+|\[[\da-f:.]+\])'
  r'(?::(\d{1,5}))?'
  r'(?:[/?#]\S*)?$',
  caseSensitive: false,
);

/// What is wrong with a link as it is sent, https:// included.
String? linkProblem(String link) {
  if (link.isEmpty) return null;
  final match = _link.firstMatch(link);
  if (match == null ||
      int.parse(match[1] ?? '0') > 65535 ||
      Uri.tryParse(link) == null) {
    return 'Check this link. It should look like https://example.com.';
  }
  // As the server counts: an emoji is one character, not two.
  return link.runes.length > _maxLink
      ? 'This link is too long. Use one of up to $_maxLink characters.'
      : null;
}
