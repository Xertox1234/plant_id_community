/// The inputs of the event form: words, something picked, a switch and the days
/// of a repeat.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show FocusSemanticEvent;
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import 'event_parts.dart' show textScaleOf;

/// Where each input is, by its name, so that the first wrong one can be gone to.
class FormAnchors {
  final Map<String, FocusNode> _nodes = {};

  FocusNode nodeOf(String name) => _nodes[name] ??= FocusNode();

  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
  }

  /// Focuses [name], wherever on the page it is, once it is built.
  void goTo(String name) {
    final node = _nodes[name];
    final place = node?.context;
    if (node == null || place == null) return;
    node.requestFocus();
    Scrollable.ensureVisible(
      place,
      alignment: 0.2,
      duration: MediaQuery.disableAnimationsOf(place)
          ? Duration.zero
          : Durations.medium2,
      curve: Easing.standard,
    );
    place.findRenderObject()?.sendSemanticsEvent(const FocusSemanticEvent());
  }
}

/// Asks for a time, from [time] on. Both are HH:MM; null if none was picked.
Future<String?> pickTime(
  BuildContext context, {
  required String title,
  required String time,
}) async {
  final [hour, minute, ...] = time.split(':').map(int.parse).toList();
  final picked = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: hour, minute: minute),
    helpText: title,
    // For typing it is wider than a small phone, and its OK is cut off.
    initialEntryMode: MediaQuery.sizeOf(context).width < 360
        ? TimePickerEntryMode.dialOnly
        : TimePickerEntryMode.dial,
  );
  if (picked == null) return null;
  String two(int n) => '$n'.padLeft(2, '0');
  return '${two(picked.hour)}:${two(picked.minute)}';
}

/// At most [max] characters as the server counts them. Flutter's own limit takes
/// a whole emoji for one, which can be several.
class RuneLimit extends TextInputFormatter {
  const RuneLimit(this.max);

  final int max;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.runes.length <= max) return newValue;
    // A word still being put together may shrink when it is done.
    final waits =
        LengthLimitingTextInputFormatter.getDefaultMaxLengthEnforcement() ==
        MaxLengthEnforcement.truncateAfterCompositionEnds;
    if (waits && newValue.isComposingRangeValid) return newValue;
    // Full already: what was typed in the middle must not push out the end.
    if (oldValue.text.runes.length == max && oldValue.selection.isCollapsed) {
      return oldValue;
    }
    final kept = StringBuffer();
    var count = 0;
    for (final character in newValue.text.characters) {
      count += character.runes.length;
      if (count > max) break;
      kept.write(character);
    }
    final text = kept.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: newValue.selection.extentOffset.clamp(0, text.length),
      ),
    );
  }
}

/// The outline every input has. A label on its edge has one line and is cut off
/// at large text sizes, so there it goes above: see [_Labelled].
InputDecoration _outline(
  BuildContext context, {
  required String label,
  String? hint,
  String? help,
  String? error,
  bool isWrong = false,
  IconData? icon,
}) {
  final canopy = context.canopy;
  final theme = Theme.of(context).inputDecorationTheme;
  return InputDecoration(
    labelText: _isLarge(context) ? null : label,
    floatingLabelBehavior: FloatingLabelBehavior.always,
    hintText: hint,
    hintStyle: AppTypography.bodyLg.copyWith(color: canopy.ink2),
    helperText: help,
    helperMaxLines: 6,
    helperStyle: AppTypography.bodySm.copyWith(color: canopy.ink2),
    errorText: error,
    errorMaxLines: 6,
    enabledBorder: isWrong ? theme.errorBorder : null,
    focusedBorder: isWrong ? theme.focusedErrorBorder : null,
    suffixIcon: icon == null ? null : Icon(icon, size: 18, color: canopy.ink2),
    suffixIconConstraints: const BoxConstraints(minWidth: 42, minHeight: 20),
    contentPadding: EdgeInsets.fromLTRB(16, 14, icon == null ? 16 : 0, 14),
    counterText: '',
  );
}

bool _isLarge(BuildContext context) => textScaleOf(context) > 1.3;

/// [child] with its label above it, at large text sizes.
class _Labelled extends StatelessWidget {
  const _Labelled({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // The same tree at any size: another would lose what was typed.
    final isLarge = _isLarge(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isLarge)
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                label,
                style: AppTypography.uiLabel.copyWith(
                  color: context.canopy.ink2,
                ),
              ),
            ),
          ),
        KeyedSubtree(key: const ValueKey('input'), child: child),
      ],
    );
  }
}

/// Words to fill in. [value] is only where they start: after that they are what
/// was typed.
class FormWords extends StatefulWidget {
  const FormWords({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    required this.focusNode,
    this.max,
    this.hint,
    this.help,
    this.error,
    this.enabled = true,
    this.lines = 1,
    this.keyboard,
    this.capitals = TextCapitalization.sentences,
  });

  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final FocusNode focusNode;

  /// See [RuneLimit]. Null for no limit.
  final int? max;
  final String? hint;
  final String? help;
  final String? error;
  final bool enabled;
  final int lines;
  final TextInputType? keyboard;
  final TextCapitalization capitals;

  @override
  State<FormWords> createState() => _FormWordsState();
}

class _FormWordsState extends State<FormWords> {
  late final _text = TextEditingController(text: widget.value);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLink = widget.keyboard == TextInputType.url;
    return _Labelled(
      label: widget.label,
      child: Semantics(
        label: _isLarge(context) ? widget.label : null,
        child: TextField(
          controller: _text,
          focusNode: widget.focusNode,
          onChanged: widget.onChanged,
          enabled: widget.enabled,
          minLines: widget.lines,
          maxLines: widget.lines == 1 ? 1 : 12,
          keyboardType:
              widget.keyboard ??
              (widget.lines == 1 ? null : TextInputType.multiline),
          textInputAction: widget.lines == 1
              ? TextInputAction.next
              : TextInputAction.newline,
          textCapitalization: widget.capitals,
          autocorrect: !isLink,
          enableSuggestions: !isLink,
          inputFormatters: [if (widget.max case final max?) RuneLimit(max)],
          // Room for what is said under it, above the keyboard.
          scrollPadding: const EdgeInsets.fromLTRB(20, 60, 20, 72),
          style: AppTypography.bodyLg.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
          decoration: _outline(
            context,
            label: widget.label,
            hint: widget.hint,
            help: widget.help,
            error: widget.error,
          ),
        ),
      ),
    );
  }
}

/// Something picked from a list, a calendar or a clock.
class FormPick extends StatefulWidget {
  const FormPick({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    required this.focusNode,
    this.hint = '',
    this.help,
    this.error,
    this.problem,
    this.icon = LucideIcons.chevronDown,
    this.name,
  });

  final String label;

  /// Empty until something is picked: [hint] shows then.
  final String value;

  /// Null while it cannot be changed.
  final VoidCallback? onTap;
  final FocusNode focusNode;
  final String hint;
  final String? help;
  final String? error;

  /// What is wrong, where the page shows it in a place of its own: this only
  /// outlines the input, and tells a screen reader.
  final String? problem;
  final IconData? icon;

  /// What a screen reader calls it, where [label] says too little.
  final String? name;

  @override
  State<FormPick> createState() => _FormPickState();
}

class _FormPickState extends State<FormPick> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final onTap = widget.onTap;
    final isEmpty = widget.value.isEmpty;
    final radius = BorderRadius.circular(AppSpacing.rMd);
    return Semantics(
      container: true,
      button: true,
      enabled: onTap != null,
      label: widget.name ?? widget.label,
      value: isEmpty ? widget.hint : widget.value,
      hint: widget.error ?? widget.problem ?? widget.help,
      onTap: onTap,
      excludeSemantics: true,
      child: _Labelled(
        label: widget.label,
        child: InkWell(
          borderRadius: radius,
          focusNode: widget.focusNode,
          canRequestFocus: onTap != null,
          onFocusChange: (isFocused) => setState(() => _isFocused = isFocused),
          onTap: onTap,
          child: InputDecorator(
            isFocused: _isFocused,
            isEmpty: isEmpty,
            decoration: _outline(
              context,
              label: widget.label,
              help: widget.help,
              error: widget.error,
              isWrong: widget.problem != null,
              icon: widget.icon,
            ).copyWith(enabled: onTap != null),
            child: Text(
              isEmpty ? widget.hint : widget.value,
              style: AppTypography.bodyLg.copyWith(
                color: isEmpty || onTap == null
                    ? canopy.ink2
                    : Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Something that is on or off.
class FormSwitch extends StatelessWidget {
  const FormSwitch({
    super.key,
    required this.label,
    required this.help,
    required this.value,
    required this.onChanged,
    this.error,
    this.focusNode,
  });

  final String label;
  final String help;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? error;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    focusNode: focusNode,
    title: Text(
      label,
      style: AppTypography.bodyLg.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
        fontWeight: FontWeight.w600,
      ),
    ),
    // A screen reader hears all of it as the switch's own.
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [Text(help), if (error case final error?) FormError(error)],
    ),
    value: value,
    onChanged: onChanged,
  );
}

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// The days an event repeats on. Monday is 0.
class FormDays extends StatelessWidget {
  const FormDays({super.key, required this.days, required this.onToggle});

  final List<int> days;
  final ValueChanged<int>? onToggle;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppSpacing.rSm);
    final toggle = onToggle;
    Widget day(int index, {required bool isFirst, required bool isLast}) {
      final isOn = days.contains(index);
      final onTap = toggle == null ? null : () => toggle(index);
      return Semantics(
        container: true,
        button: true,
        selected: isOn,
        enabled: onTap != null,
        label: _weekdays[index],
        onTap: onTap,
        excludeSemantics: true,
        // 44 to look at, 48 to press, and so is the gap beside it.
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.fromLTRB(isFirst ? 0 : 3, 2, isLast ? 0 : 3, 2),
            child: Ink(
              decoration: BoxDecoration(
                gradient: isOn ? canopy.ctaGradient : null,
                border: isOn ? null : Border.all(color: canopy.line2),
                borderRadius: radius,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Center(
                  child: Text(
                    _weekdays[index][0],
                    style: AppTypography.buttonSm.copyWith(
                      color: isOn ? colors.onPrimary : canopy.ink2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Opacity(
      opacity: toggle == null ? 0.6 : 1,
      child: LayoutBuilder(
        builder: (context, box) {
          // Seven of at least 48 beside one another, or on two rows.
          final perRow = box.maxWidth >= 7 * 48 ? 7 : 4;
          Widget row(int from, int to) => Row(
            children: [
              for (var i = from; i < from + perRow; i++)
                Expanded(
                  child: i < to
                      ? day(
                          i,
                          isFirst: i == from,
                          isLast: i == from + perRow - 1,
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          );
          return Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                row(0, perRow),
                if (perRow < 7) ...[const SizedBox(height: 4), row(perRow, 7)],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// What is wrong with the inputs above it, where they cannot say so themselves.
class FormError extends StatelessWidget {
  const FormError(this.text, {super.key, this.indent = 0});

  final String text;
  final double indent;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: 6, left: indent, right: indent),
    child: Text(
      text,
      style: AppTypography.bodySm.copyWith(
        color: Theme.of(context).colorScheme.error,
      ),
    ),
  );
}
