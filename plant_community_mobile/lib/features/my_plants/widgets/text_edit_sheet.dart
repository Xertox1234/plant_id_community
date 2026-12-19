import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MaxLengthEnforcement;

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';

/// A bottom sheet to edit one text field of a plant (its name or notes).
/// Save is off while the text is over [maxLength] (the server's limit), or
/// blank when [allowBlank] is false: a refused value is never sent.
class TextEditSheet extends StatefulWidget {
  const TextEditSheet({
    super.key,
    required this.title,
    required this.initial,
    required this.maxLength,
    this.allowBlank = true,
    this.multiline = false,
    this.hint,
  });

  final String title;
  final String initial;
  final int maxLength;
  final bool allowBlank;
  final bool multiline;
  final String? hint;

  /// Shows the sheet; completes with the new text (trimmed), or null when it
  /// was closed without saving.
  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String initial,
    required int maxLength,
    bool allowBlank = true,
    bool multiline = false,
    String? hint,
  }) => showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => TextEditSheet(
      title: title,
      initial: initial,
      maxLength: maxLength,
      allowBlank: allowBlank,
      multiline: multiline,
      hint: hint,
    ),
  );

  @override
  State<TextEditSheet> createState() => _TextEditSheetState();
}

class _TextEditSheetState extends State<TextEditSheet> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? get _error {
    final text = _controller.text;
    // Code points, as the server's max_length counts them.
    if (text.trim().runes.length > widget.maxLength) {
      return 'Use ${widget.maxLength} characters or fewer.';
    }
    if (!widget.allowBlank && text.trim().isEmpty) {
      return 'Enter a name.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final error = _error;
    final blankName = !widget.allowBlank && _controller.text.trim().isEmpty;
    return Padding(
      // Rises with the keyboard, so the field and Save stay in view.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          ext.padScreen,
          0,
          ext.padScreen,
          AppSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                widget.title,
                style: AppTypography.h3.copyWith(color: cs.onSurface),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLength: widget.maxLength,
              // Not enforced: over-long text stays visible with the error,
              // rather than being cut off without a word.
              maxLengthEnforcement: MaxLengthEnforcement.none,
              minLines: widget.multiline ? 4 : 1,
              maxLines: widget.multiline ? 10 : 1,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: widget.multiline
                  ? TextInputAction.newline
                  : TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: widget.multiline ? null : (_) => _save(),
              style: AppTypography.body.copyWith(color: cs.onSurface),
              decoration: InputDecoration(
                hintText: widget.hint,
                // A blank name only disables Save; the error is for a limit
                // the owner went past.
                errorText: blankName ? null : error,
                // The built-in counter counts characters, not code points,
                // and could disagree with the error.
                counterText: '',
                filled: true,
                fillColor: ext.surface2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.rTileMd),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            // Side by side, or stacked when large text leaves no room.
            OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: AppSpacing.sm,
              overflowSpacing: AppSpacing.xs,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: TextButton.styleFrom(minimumSize: const Size(64, 44)),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: error == null ? _save : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(88, 44),
                  ),
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _save() {
    if (_error != null) return;
    Navigator.of(context).pop(_controller.text.trim());
  }
}
