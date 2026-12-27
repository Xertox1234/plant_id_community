/// The pieces the list, the event page and the host's sheets are built from.
library;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_accents.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../forum/models/forum_author.dart';
import '../../forum/widgets/author_identity.dart';

/// The reader's text scale, measured at body size: Android scales large type
/// less than small type.
double textScaleOf(BuildContext context) {
  final body = AppTypography.body.fontSize ?? 14;
  return MediaQuery.textScalerOf(context).scale(body) / body;
}

enum EventLabelKind {
  cancelled('Cancelled', LucideIcons.calendarX2),
  attending('Attending', LucideIcons.check),
  hosting('Hosting', null);

  const EventLabelKind(this.text, this.icon);

  final String text;
  final IconData? icon;
}

/// What a date is to the viewer: "Cancelled", "Attending" or "Hosting".
///
/// In the dark theme the words are pale: in the label's own colour they were
/// under 4.5:1 on its fill.
class EventLabel extends StatelessWidget {
  const EventLabel(this.kind, {super.key});

  final EventLabelKind kind;

  /// The pale red Home's "late" chip uses.
  static const _paleRed = Color(0xFFF8CABC);

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (tone, pale) = switch (kind) {
      EventLabelKind.cancelled => (colors.error, _paleRed),
      EventLabelKind.attending => (canopy.statusOk, colors.onSurface),
      EventLabelKind.hosting => (canopy.ink2, colors.onSurface),
    };
    return CanopyChip(
      label: kind.text,
      tone: tone,
      ink: theme.brightness == Brightness.dark ? pale : null,
      icon: kind.icon,
    );
  }
}

/// Side by side while the width, divided by the text scale, is at least
/// [need]; else one above the other.
class Pair extends StatelessWidget {
  const Pair({
    super.key,
    required this.first,
    required this.second,
    required this.need,
    this.firstFlex = 1,
    this.secondFlex = 1,
    this.gapWidth = 8,
    this.gapHeight = 8,
  });

  final Widget first;
  final Widget second;
  final double need;
  final int firstFlex;
  final int secondFlex;
  final double gapWidth;
  final double gapHeight;

  @override
  Widget build(BuildContext context) {
    final scale = textScaleOf(context);
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth / scale < need
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                first,
                SizedBox(height: gapHeight),
                second,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: firstFlex, child: first),
                SizedBox(width: gapWidth),
                Expanded(flex: secondFlex, child: second),
              ],
            ),
    );
  }
}

/// A small icon and its words. [strong] for the line that matters most.
class Line extends StatelessWidget {
  const Line({
    super.key,
    required this.icon,
    required this.text,
    this.strong = false,
    this.style = AppTypography.body,
  });

  final IconData icon;
  final String text;
  final bool strong;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: AppSpacing.iconSM, color: canopy.ink2),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: style.copyWith(
              color: strong
                  ? Theme.of(context).colorScheme.onSurface
                  : canopy.ink2,
              fontWeight: strong ? FontWeight.w600 : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// Two choices side by side: Upcoming or Past, In person or Online.
class Two extends StatelessWidget {
  const Two({
    super.key,
    required this.first,
    required this.second,
    required this.isFirst,
    required this.onChanged,
  });

  final String first;
  final String second;

  /// Whether [first] is the chosen one.
  final bool isFirst;

  /// Told true for [first], false for [second].
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    Widget half({required bool isLeading}) {
      final label = isLeading ? first : second;
      final on = isLeading == isFirst;
      void choose() => onChanged(isLeading);
      return Expanded(
        child: Semantics(
          container: true,
          button: true,
          selected: on,
          inMutuallyExclusiveGroup: true,
          label: label,
          onTap: choose,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(AppSpacing.rPill),
            onTap: choose,
            child: Padding(
              // The 4 round each half is part of what can be pressed.
              padding: EdgeInsets.fromLTRB(
                isLeading ? 4 : 0,
                4,
                isLeading ? 0 : 4,
                4,
              ),
              child: Container(
                constraints: const BoxConstraints(minHeight: 40),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: on ? colors.primary : null,
                  borderRadius: BorderRadius.circular(AppSpacing.rPill),
                ),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: AppTypography.buttonSm.copyWith(
                    color: on ? colors.onPrimary : canopy.ink2,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: canopy.surface2,
        border: Border.all(color: canopy.line),
        borderRadius: BorderRadius.circular(AppSpacing.rPill),
      ),
      child: Material(
        type: MaterialType.transparency,
        // Both halves as tall as the taller, when one label wraps.
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [half(isLeading: true), half(isLeading: false)],
          ),
        ),
      ),
    );
  }
}

/// A filter or a category to choose. [drop] shows that it opens a list.
class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    required this.onTap,
    this.on = false,
    this.drop = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool on;
  final bool drop;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppSpacing.rPill);
    return Semantics(
      container: true,
      button: true,
      selected: on,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      // 40 to look at, 48 to press.
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Container(
            constraints: const BoxConstraints(minHeight: 40, minWidth: 48),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: on ? colors.primary : canopy.surface2,
              border: Border.all(color: on ? colors.primary : canopy.line2),
              borderRadius: radius,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    label,
                    style: AppTypography.buttonSm.copyWith(
                      color: on ? colors.onPrimary : colors.onSurface,
                    ),
                  ),
                ),
                if (drop) ...[
                  const SizedBox(width: 4),
                  Icon(
                    LucideIcons.chevronDown,
                    size: AppSpacing.iconSM,
                    color: on ? colors.onPrimary : canopy.ink2,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// An outlined row with an icon: the forum thread's place on the event page.
class RowBox extends StatelessWidget {
  const RowBox({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trail,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final IconData? trail;

  /// Null for a row that only says something.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final radius = BorderRadius.circular(AppSpacing.rMd);
    final trailing = trail;
    final row = Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: AppSpacing.iconMD, color: canopy.ink2),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.bodyLg.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  subtitle,
                  style: AppTypography.bodySm.copyWith(color: canopy.ink2),
                ),
              ],
            ),
          ),
          if (trailing != null)
            Icon(trailing, size: AppSpacing.iconMD, color: canopy.ink2),
        ],
      ),
    );
    final box = Material(
      color: canopy.surface2,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: canopy.line2),
      ),
      child: onTap == null
          ? row
          : InkWell(borderRadius: radius, onTap: onTap, child: row),
    );
    if (onTap == null) return MergeSemantics(child: box);
    return Semantics(
      container: true,
      button: true,
      label: '$title\n$subtitle',
      onTap: onTap,
      excludeSemantics: true,
      child: box,
    );
  }
}

/// A tinted notice with a title, for trouble: cancelled, failed. It is
/// announced when it appears.
class Trouble extends StatelessWidget {
  const Trouble({
    super.key,
    required this.icon,
    required this.title,
    this.lines = const [],
    this.action,
    this.actionName,
    this.onAction,
    this.other,
    this.onOther,
  });

  /// Null for a notice with no icon.
  final IconData? icon;
  final String title;
  final List<String> lines;
  final String? action;

  /// What a screen reader calls [action], where the words need more.
  final String? actionName;
  final VoidCallback? onAction;

  /// A second, quieter thing to do, beside [action].
  final String? other;
  final VoidCallback? onOther;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    final glyph = icon;
    final buttons = [
      if (action case final label?)
        (label, actionName, onAction, ClayButtonVariant.outline),
      if (other case final label?)
        (label, null, onOther, ClayButtonVariant.ghost),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.error.withValues(alpha: 0.10),
        border: Border.all(color: colors.error.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(AppSpacing.rMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (glyph != null) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            glyph,
                            size: AppSpacing.iconMD,
                            color: colors.error,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          style: AppTypography.lead.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  for (final line in lines)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        line,
                        style: AppTypography.body.copyWith(color: canopy.ink2),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (buttons.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (label, name, onPressed, variant) in buttons)
                    Semantics(
                      container: name != null,
                      button: name == null ? null : true,
                      label: name,
                      onTap: name == null ? null : onPressed,
                      excludeSemantics: name != null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: ClayButton(
                          label: label,
                          onPressed: onPressed,
                          variant: variant,
                          size: ClayButtonSize.medium,
                          wrap: true,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A member's picture beside their username: the forum's avatar. Hidden from
/// screen readers, since the name is there.
class Face extends StatelessWidget {
  const Face({
    super.key,
    required this.username,
    this.avatarUrl,
    this.size = 24,
  });

  final String username;
  final String? avatarUrl;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AuthorAvatar(
      author: ForumAuthor(
        username: username,
        displayName: username,
        avatar: avatarUrl,
      ),
      radius: size / 2,
    ),
  );
}

/// Words to press, underlined.
class UnderlinedButton extends StatelessWidget {
  const UnderlinedButton({
    super.key,
    required this.label,
    required this.onTap,
    this.isLink = false,
  });

  final String label;
  final VoidCallback? onTap;

  /// Whether it leaves the app.
  final bool isLink;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: !isLink,
    link: isLink,
    enabled: onTap != null,
    label: label,
    onTap: onTap,
    excludeSemantics: true,
    child: InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            style: AppTypography.body.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ),
    ),
  );
}
