/// The bottom sheet the events screens share, and the choices inside one.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_notice.dart';
import '../../../shared/widgets/clay_button.dart';
import 'event_parts.dart';

/// Opens an [EventSheet], over the tabs.
///
/// An EventSheet is opened only this way: it draws its own handle, so that
/// while busy it can hold a drag on any part of itself. For a sheet that goes
/// busy or shows an error while open, have [builder] watch that state.
Future<T?> showEventSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) => showModalBottomSheet<T>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: false,
  builder: builder,
);

/// A title, whatever the sheet asks or says, and its two buttons.
///
/// While [busy] nothing closes it: not the buttons, an outside tap, a drag or
/// the system back. The caller still pops it when the work is done.
///
/// It leaves a tenth of the screen free to tap, keyboard up or not. Its handle
/// stays put above what scrolls, and so does the title where there is room.
class EventSheet extends StatelessWidget {
  const EventSheet({
    super.key,
    required this.title,
    required this.children,
    required this.confirm,
    required this.back,
    this.onConfirm,
    this.onBack,
    this.danger = false,
    this.busy = false,
    this.held = false,
    this.error,
  }) : assert(
         !busy || confirm != null,
         'Progress is shown in the confirm button.',
       );

  static const _working = 'In progress';

  final String title;
  final List<Widget> children;

  /// The two buttons' words. Null for a sheet that has no such button.
  final String? confirm;
  final String? back;

  /// Null while the sheet is not ready to be confirmed.
  final VoidCallback? onConfirm;

  /// Closes the sheet unless given.
  final VoidCallback? onBack;

  /// For what cannot be undone.
  final bool danger;
  final bool busy;

  /// Something is filled in: an outside tap or a drag would lose it. The sheet
  /// then closes only by what the caller does, so it gives [onBack].
  final bool held;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final yes = confirm;
    final no = back;
    final trouble = error;
    // Held in place: a tree that changed shape would lose what was typed.
    final holdDrag = busy || held ? (Object _) {} : null;
    final largeText = textScaleOf(context) > 1.3;
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: AppTypography.h2.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
    return PopScope(
      canPop: !busy && !held,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onVerticalDragStart: holdDrag,
        onVerticalDragUpdate: holdDrag,
        onVerticalDragEnd: holdDrag,
        child: LayoutBuilder(
          builder: (context, box) {
            final screen = media.size.height;
            // At least a fingertip of scrim, and a tenth of the screen.
            final height = math.max(
              0.0,
              math.min(box.maxHeight - 48, screen * 0.9) - keyboard,
            );
            // A title of large text, or over a keyboard on a small phone,
            // would leave nothing to scroll in.
            final fixed = !largeText && height >= 240;
            // Empty, not absent: what is typed below keeps its place.
            Widget titled(bool here) =>
                here ? heading : const SizedBox.shrink();
            return Padding(
              padding: EdgeInsets.only(bottom: keyboard),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Alone up here, the handle is 48 to drag by.
                          SizedBox(
                            height: fixed ? 32 : 48,
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: Container(
                                width: 32,
                                height: 4,
                                margin: const EdgeInsets.only(top: 10),
                                decoration: BoxDecoration(
                                  color: canopy.line2,
                                  borderRadius: BorderRadius.circular(
                                    AppSpacing.rPill,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          titled(fixed),
                        ],
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          20,
                          0,
                          20,
                          keyboard > 0
                              ? 20
                              : math.max(media.padding.bottom, 20),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            titled(!fixed),
                            ...children,
                            if (trouble != null) ...[
                              const SizedBox(height: 16),
                              CanopyNotice(
                                tone: CanopyNoticeTone.error,
                                message: trouble,
                              ),
                            ],
                            if (yes != null || no != null)
                              const SizedBox(height: 22),
                            if (yes != null) _confirmButton(context, yes),
                            if (yes != null && no != null)
                              const SizedBox(height: 8),
                            if (no != null)
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 48,
                                ),
                                child: ClayButton(
                                  label: no,
                                  variant: ClayButtonVariant.outline,
                                  size: ClayButtonSize.medium,
                                  fullWidth: true,
                                  wrap: true,
                                  onPressed: busy
                                      ? null
                                      : onBack ??
                                            () => Navigator.of(
                                              context,
                                            ).maybePop(),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _confirmButton(BuildContext context, String label) {
    if (!danger) {
      return ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: ClayButton(
          label: label,
          size: ClayButtonSize.medium,
          fullWidth: true,
          wrap: true,
          loading: busy,
          loadingSemanticsLabel: _working,
          onPressed: onConfirm,
        ),
      );
    }
    // ClayButton has no destructive variant.
    final colors = Theme.of(context).colorScheme;
    final off = busy || onConfirm == null;
    return Opacity(
      opacity: off ? 0.5 : 1,
      child: SizedBox(
        width: double.infinity,
        child: FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: colors.error,
            foregroundColor: colors.onError,
            disabledBackgroundColor: colors.error,
            disabledForegroundColor: colors.onError,
            minimumSize: const Size(0, 48),
          ),
          onPressed: off ? null : onConfirm,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy) ...[
                SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colors.onError,
                    semanticsLabel: _working,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(label, textAlign: TextAlign.center)),
            ],
          ),
        ),
      ),
    );
  }
}

/// One choice of several in a sheet.
class PickRow extends StatelessWidget {
  const PickRow({
    super.key,
    required this.title,
    required this.selected,
    required this.onTap,
    this.subtitle = '',
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppSpacing.rMd);
    final row = Semantics(
      container: true,
      enabled: onTap != null,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      label: subtitle.isEmpty ? title : '$title\n$subtitle',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? canopy.surface3 : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? colors.primary : canopy.line2,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 20,
                  height: 20,
                  margin: const EdgeInsets.only(top: 1),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? colors.primary : canopy.ink3,
                      width: 2,
                    ),
                  ),
                  child: selected
                      ? Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.primary,
                          ),
                        )
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AppTypography.bodyLg.copyWith(
                          color: colors.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: AppTypography.body.copyWith(
                            color: canopy.ink2,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // The app's look for a control that takes no presses.
    return Opacity(opacity: onTap == null ? 0.5 : 1, child: row);
  }
}
