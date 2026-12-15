import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// Renders a forum `paragraph` block's sanitized HTML into styled text.
///
/// The server sanitizes paragraph HTML to the forum nh3 allowlist, mirrored by
/// the web `FORUM` DOMPurify preset — `p, br, strong/b, em/i, a, ul, ol, li,
/// code, span.mention`. This renderer walks that (already-safe) DOM into
/// [TextSpan]s: bold/italic/inline-code get text styles, links become tappable
/// (via [onOpenLink]), `<span class="mention">` is tinted, and block elements
/// (`p`, `br`, `li`) introduce line breaks. Anything outside the allowlist
/// contributes its text only, never raw markup.
///
/// The blog reuses it for Wagtail's stored rich-text format (todo 460), which
/// adds three things the forum never sends: `h2`–`h4` headings, internal
/// links as `<a linktype="page" id="N">` with no `href` ([onOpenPage]), and
/// inline images as a text-less `<embed embedtype="image" id="N">`
/// ([inlineImageBuilder]).
class ForumHtmlText extends StatefulWidget {
  const ForumHtmlText(
    this.html, {
    super.key,
    this.onOpenLink,
    this.onOpenPage,
    this.inlineImageBuilder,
  });

  final String html;

  /// Called with the `href` when a link is tapped. When null, links render
  /// styled but inert.
  final void Function(String href)? onOpenLink;

  /// Called with the page id when a Wagtail internal link
  /// (`<a linktype="page" id="N">`) is tapped. When null, those links render
  /// styled but inert.
  final void Function(int pageId)? onOpenPage;

  /// Builds a Wagtail inline image (`<embed embedtype="image" id="N"
  /// alt="…">`). When null, or when it returns null, the image is dropped.
  final Widget? Function(int imageId, String alt)? inlineImageBuilder;

  @override
  State<ForumHtmlText> createState() => _ForumHtmlTextState();
}

class _ForumHtmlTextState extends State<ForumHtmlText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Recognizers are rebuilt every build; dispose the previous batch first so
    // they don't accumulate across rebuilds (scroll, theme change).
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();

    final theme = Theme.of(context);
    final baseStyle =
        theme.textTheme.bodyMedium ?? const TextStyle(fontSize: 14);
    final fragment = html_parser.parseFragment(widget.html);
    final spans = <InlineSpan>[];
    for (final node in fragment.nodes) {
      _appendNode(node, baseStyle, theme, spans);
    }
    return Text.rich(TextSpan(children: spans, style: baseStyle));
  }

  void _appendNode(
    dom.Node node,
    TextStyle style,
    ThemeData theme,
    List<InlineSpan> out,
  ) {
    if (node is dom.Text) {
      out.add(TextSpan(text: node.text, style: style));
      return;
    }
    if (node is! dom.Element) return;

    final tag = node.localName;
    switch (tag) {
      case 'br':
        out.add(const TextSpan(text: '\n'));
        return;
      case 'p':
        if (out.isNotEmpty) out.add(const TextSpan(text: '\n\n'));
        _appendChildren(node, style, theme, out);
        return;
      case 'h2':
      case 'h3':
      case 'h4':
        // A heading is its own block, never run into the text around it.
        if (out.isNotEmpty) out.add(const TextSpan(text: '\n\n'));
        final heading = tag == 'h2'
            ? theme.textTheme.titleLarge
            : theme.textTheme.titleMedium;
        _appendChildren(
          node,
          style.merge(heading).copyWith(fontWeight: FontWeight.w700),
          theme,
          out,
        );
        return;
      case 'embed':
        final imageId = int.tryParse(node.attributes['id'] ?? '');
        final builder = widget.inlineImageBuilder;
        if (node.attributes['embedtype'] != 'image' ||
            imageId == null ||
            builder == null) {
          return;
        }
        final image = builder(imageId, node.attributes['alt'] ?? '');
        if (image == null) return;
        if (out.isNotEmpty) out.add(const TextSpan(text: '\n'));
        out.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: SizedBox(width: double.infinity, child: image),
          ),
        );
        return;
      case 'strong':
      case 'b':
        _appendChildren(
          node,
          style.copyWith(fontWeight: FontWeight.bold),
          theme,
          out,
        );
        return;
      case 'em':
      case 'i':
        _appendChildren(
          node,
          style.copyWith(fontStyle: FontStyle.italic),
          theme,
          out,
        );
        return;
      case 'code':
        _appendChildren(
          node,
          style.copyWith(
            fontFamily: 'monospace',
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
          ),
          theme,
          out,
        );
        return;
      case 'a':
        final href = node.attributes['href'];
        final linkStyle = style.copyWith(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        );
        final onOpen = widget.onOpenLink;
        final onOpenPage = widget.onOpenPage;
        final pageId = node.attributes['linktype'] == 'page'
            ? int.tryParse(node.attributes['id'] ?? '')
            : null;
        TapGestureRecognizer? recognizer;
        if (href != null && href.isNotEmpty && onOpen != null) {
          recognizer = TapGestureRecognizer()..onTap = () => onOpen(href);
          _recognizers.add(recognizer);
        } else if (pageId != null && onOpenPage != null) {
          recognizer = TapGestureRecognizer()..onTap = () => onOpenPage(pageId);
          _recognizers.add(recognizer);
        }
        // Links may wrap styled children; render their text with the link
        // style and attach the tap recognizer.
        out.add(
          TextSpan(text: node.text, style: linkStyle, recognizer: recognizer),
        );
        return;
      case 'ul':
      case 'ol':
        var index = 0;
        for (final li in node.children.where((e) => e.localName == 'li')) {
          index++;
          if (out.isNotEmpty) out.add(const TextSpan(text: '\n'));
          out.add(
            TextSpan(text: tag == 'ol' ? '$index. ' : '•  ', style: style),
          );
          // Render the item into its own list so a leading `<p>` (TipTap
          // wraps every item's text in one) sees nothing before it and does
          // not push the text two lines below its marker.
          final item = <InlineSpan>[];
          _appendChildren(li, style, theme, item);
          out.addAll(item);
        }
        return;
      case 'span':
        final isMention = (node.attributes['class'] ?? '').contains('mention');
        _appendChildren(
          node,
          isMention
              ? style.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                )
              : style,
          theme,
          out,
        );
        return;
      default:
        // Unknown/other tags: contribute their text content only.
        _appendChildren(node, style, theme, out);
        return;
    }
  }

  void _appendChildren(
    dom.Node node,
    TextStyle style,
    ThemeData theme,
    List<InlineSpan> out,
  ) {
    for (final child in node.nodes) {
      _appendNode(child, style, theme, out);
    }
  }
}
