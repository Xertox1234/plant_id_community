import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../models/event.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import 'event_parts.dart' show textScaleOf;
import 'event_sheets.dart';

enum ReportEnd {
  sent,

  /// The event was removed meanwhile.
  gone,
}

/// Asks why, and sends the report. Null when it was closed without sending.
Future<ReportEnd?> showReportSheet(BuildContext context, String slug) =>
    showEventSheet(context, builder: (_) => _ReportSheet(slug));

class _ReportSheet extends ConsumerStatefulWidget {
  const _ReportSheet(this.slug);

  final String slug;

  @override
  ConsumerState<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends ConsumerState<_ReportSheet> {
  static const _reasons = {
    ReportReason.spam: 'Spam',
    ReportReason.wrongInfo: 'Wrong information',
    ReportReason.unsafe: 'Unsafe',
    ReportReason.other: 'Something else',
  };

  static const _detailLabel = 'Anything else we should know?';

  final _detail = TextEditingController();
  ReportReason? _reason;
  bool _isSending = false;
  String? _error;

  @override
  void dispose() {
    _detail.dispose();
    super.dispose();
  }

  /// Once the sheet is closing this does nothing: a pop would take the page
  /// under it. A page can have opened above it, and stays.
  void _close([ReportEnd? end]) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);
    route.isCurrent ? navigator.pop(end) : navigator.removeRoute(route, end);
  }

  Future<void> _send() async {
    if (_isSending) return;
    final reason = _reason;
    if (reason == null) {
      setState(() => _error = 'Pick a reason.');
      return;
    }
    setState(() {
      _isSending = true;
      _error = null;
    });
    try {
      await ref
          .read(eventsApiProvider)
          .report(widget.slug, reason, _detail.text.trim());
      if (mounted) _close(ReportEnd.sent);
    } catch (e) {
      if (!mounted) return;
      if (e is EventFailure && e.kind == FailureKind.gone) {
        return _close(ReportEnd.gone);
      }
      setState(() {
        _isSending = false;
        _error = eventErrorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // It was opened by someone else.
    ref.listen(forumViewerProvider, (_, _) => _close());
    final largeText = textScaleOf(context) > 1.3;
    return EventSheet(
      title: 'Report this event',
      confirm: 'Send report',
      back: 'Back',
      busy: _isSending,
      error: _error,
      onConfirm: _send,
      children: [
        const SizedBox(height: 16),
        for (final MapEntry(key: reason, value: label) in _reasons.entries)
          Padding(
            padding: EdgeInsets.only(
              top: reason == _reasons.keys.first ? 0 : 8,
            ),
            child: PickRow(
              title: label,
              selected: _reason == reason,
              onTap: _isSending
                  ? null
                  : () => setState(() {
                      _reason = reason;
                      _error = null;
                    }),
            ),
          ),
        const SizedBox(height: 20),
        // A label on the field's own edge has one line, and is cut off there.
        if (largeText) ...[
          ExcludeSemantics(
            child: Text(
              _detailLabel,
              style: AppTypography.body.copyWith(color: context.canopy.ink2),
            ),
          ),
          const SizedBox(height: 8),
        ],
        Semantics(
          label: largeText ? _detailLabel : null,
          child: TextField(
            controller: _detail,
            enabled: !_isSending,
            minLines: 2,
            maxLines: 5,
            maxLength: 1000,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: largeText ? null : _detailLabel,
              floatingLabelBehavior: FloatingLabelBehavior.always,
              hintText: 'Optional',
              counterText: '',
            ),
          ),
        ),
      ],
    );
  }
}
