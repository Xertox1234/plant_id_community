import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../models/my_plant.dart';
import 'plant_tile.dart' show PlantPhoto;

/// How a [DueRow] is laid out.
enum DueRowStyle {
  /// The tab's "Needs care today": a 40-pt thumbnail and a "Watered" /
  /// "Fed" button.
  button,

  /// The Care list (mockup screen 3): a 48-pt thumbnail on the card
  /// surface, the care icon in the line under the name, a check box, and
  /// the rest of the row opening the plant.
  checkBox,
}

/// One task in "Needs care today": the plant's thumbnail, its name, "Water ·
/// due today" (or "· 1 day late", in berry), and a one-tap "Watered" /
/// "Fed" button.
///
/// With [DueRowStyle.checkBox] it is a Care list row instead: "Water · was
/// due yesterday" / "· every 7 days" / "· Sun, Dec 21", a check box when
/// [onDone] is set, and [onOpen] on the rest of the row. [DueRow.done] is a
/// care log there: "Watered · Tue 9:14" and a filled box.
class DueRow extends StatelessWidget {
  const DueRow({
    super.key,
    required this.plant,
    required this.task,
    this.onDone,
    this.now,
    this.style = DueRowStyle.button,
    this.onOpen,
  }) : entry = null;

  /// A Care list row for care already logged ([entry]); no check box.
  const DueRow.done({
    super.key,
    required this.plant,
    required CareEntry this.entry,
    this.now,
    this.onOpen,
  }) : task = null,
       onDone = null,
       style = DueRowStyle.checkBox;

  final MyPlant plant;

  /// The pending task; null for a [DueRow.done] row.
  final NextTask? task;

  /// The care log of a [DueRow.done] row.
  final CareEntry? entry;

  /// Logs the task; null shows no button or check box.
  final VoidCallback? onDone;

  /// The clock for the due copy; defaults to [DateTime.now].
  final DateTime Function()? now;

  final DueRowStyle style;

  /// Opens the plant ([DueRowStyle.checkBox] only).
  final VoidCallback? onOpen;

  static Key doneKeyFor(String plantUuid, String taskType) =>
      ValueKey('due-done-$plantUuid-$taskType');

  bool get done => entry != null;

  String get _type => task?.taskType ?? entry!.activityType;

  bool get _watering => _type == 'watering';

  String get _name =>
      plant.commonName.trim().isEmpty ? plant.scientificName : plant.commonName;

  @override
  Widget build(BuildContext context) {
    if (style == DueRowStyle.checkBox) return _CareListRow(row: this);
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final task = this.task!;
    final days = daysUntil(task.scheduledDate, (now ?? DateTime.now)());
    final what = _watering ? 'Water' : 'Fertilize';
    final when = days == 0
        ? 'due today'
        : dueLabel(task.scheduledDate, (now ?? DateTime.now)());
    final late = days < 0;
    final doneLabel = _watering ? 'Watered' : 'Fed';
    final name = _name;
    final onDone = this.onDone;

    final photo = ClipRRect(
      borderRadius: BorderRadius.circular(AppSpacing.rTileSm),
      child: SizedBox.square(
        dimension: _photoSize,
        child: ExcludeSemantics(child: PlantPhoto(plant: plant)),
      ),
    );
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.body.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            height: 1.2,
            color: cs.onSurface,
          ),
        ),
        Text(
          '$what · $when',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.meta.copyWith(
            fontSize: 12.5,
            color: late ? ext.berry : ext.ink3,
            fontWeight: late ? FontWeight.w500 : null,
          ),
        ),
      ],
    );
    final button = onDone == null
        ? null
        : Semantics(
            button: true,
            label: '$doneLabel: $name',
            onTap: onDone,
            excludeSemantics: true,
            child: OutlinedButton.icon(
              key: doneKeyFor(plant.uuid, task.taskType),
              onPressed: onDone,
              icon: Icon(
                LucideIcons.check,
                size: _checkSize,
                color: cs.primary,
              ),
              label: Text(doneLabel),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 44),
                tapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: _buttonPadX),
                foregroundColor: cs.primary,
                backgroundColor: ext.surface2,
                side: BorderSide(color: ext.line2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.rTileSm),
                ),
                textStyle: _buttonTextStyle,
              ),
            ),
          );

    return Container(
      padding: const EdgeInsets.fromLTRB(9, 9, 10, 9),
      decoration: BoxDecoration(
        color: ext.surface2,
        borderRadius: BorderRadius.circular(AppSpacing.rMd),
        border: Border.all(color: ext.line),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final top = Row(
            children: [
              photo,
              const SizedBox(width: _photoGap),
              Expanded(child: text),
            ],
          );
          if (button == null) return top;
          // At large text the button would squeeze the name to nothing
          // (61 pt over on a 375-pt phone at the largest size): put it
          // under the name instead.
          final beside =
              _photoSize +
                  _photoGap +
                  _minTextWidth +
                  AppSpacing.sm +
                  _buttonWidth(context, doneLabel) <=
              constraints.maxWidth;
          if (!beside) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                top,
                const SizedBox(height: AppSpacing.sm),
                button,
              ],
            );
          }
          return Row(
            children: [
              photo,
              const SizedBox(width: _photoGap),
              Expanded(child: text),
              const SizedBox(width: AppSpacing.sm),
              button,
            ],
          );
        },
      ),
    );
  }

  static const _photoSize = 40.0;
  static const _photoGap = 10.0;
  static const _checkSize = 15.0;
  static const _buttonPadX = 12.0;

  /// The least room the name keeps beside the button.
  static const _minTextWidth = 96.0;

  static TextStyle get _buttonTextStyle =>
      AppTypography.body.copyWith(fontSize: 13, fontWeight: FontWeight.w600);

  /// The Watered / Fed button's natural width at the current text size:
  /// label, check icon, the icon gap (8), padding and border.
  static double _buttonWidth(BuildContext context, String label) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: _buttonTextStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width + _checkSize + 8 + 2 * _buttonPadX + 2;
    painter.dispose();
    return width;
  }
}

/// [DueRowStyle.checkBox]'s layout.
class _CareListRow extends StatelessWidget {
  const _CareListRow({required this.row});

  final DueRow row;

  /// "was due yesterday", "3 days late", "every 7 days" (or "due today"
  /// with no interval), "Sun, Dec 21"; for a log, "Tue 9:14".
  String _when(BuildContext context, int days) {
    final entry = row.entry;
    if (entry != null) {
      final at = entry.logDate.toLocal();
      final time = MediaQuery.alwaysUse24HourFormatOf(context)
          ? DateFormat.Hm().format(at)
          : DateFormat.jm().format(at);
      return '${DateFormat.E().format(at)} $time';
    }
    if (days == -1) return 'was due yesterday';
    if (days < 0) return '${-days} days late';
    if (days == 0) {
      final interval = row._watering
          ? row.plant.care.wateringDays
          : row.plant.care.fertilizingDays;
      if (interval == null || interval <= 0) return 'due today';
      return interval == 1 ? 'every day' : 'every $interval days';
    }
    return DateFormat('EEE, MMM d').format(row.task!.scheduledDate.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final task = row.task;
    // A log has no due day: only a pending task is counted against the clock.
    final days = task == null
        ? 0
        : daysUntil(task.scheduledDate, (row.now ?? DateTime.now)());
    final late = task != null && days < 0;
    final what = row.done
        ? (row._watering ? 'Watered' : 'Fed')
        : (row._watering ? 'Water' : 'Fertilize');
    final line = '$what · ${_when(context, days)}';
    final name = row._name;
    final radius = BorderRadius.circular(AppSpacing.rMd);
    final onDone = row.onDone;
    final lineColor = late ? ext.berry : ext.ink3;
    final scaler = MediaQuery.textScalerOf(context);
    final lineStyle = AppTypography.meta.copyWith(
      fontSize: 12.5,
      color: lineColor,
      fontWeight: late ? FontWeight.w500 : null,
    );

    final open = Semantics(
      button: row.onOpen != null,
      label: '$name. $line',
      hint: row.onOpen == null ? null : 'Opens the plant',
      onTap: row.onOpen,
      excludeSemantics: true,
      child: InkWell(
        onTap: row.onOpen,
        borderRadius: radius,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppSpacing.rTileMd),
                child: SizedBox.square(
                  dimension: 48,
                  child: PlantPhoto(plant: row.plant),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.body.copyWith(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    // The icon grows with the text and is centred on the
                    // first line, so a wrapped line keeps it beside its
                    // start instead of floating low and small.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          height:
                              scaler.scale(lineStyle.fontSize!) *
                              lineStyle.height!,
                          child: Center(
                            child: Icon(
                              row._watering
                                  ? LucideIcons.droplet
                                  : LucideIcons.sprout,
                              size: scaler.scale(14),
                              color: lineColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            line,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: lineStyle,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: ext.gradCard,
          stops: ext.gradCardStops,
        ),
        borderRadius: radius,
        border: Border.all(color: ext.line),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Expanded(child: open),
            if (row.done)
              const Padding(
                padding: EdgeInsets.only(right: 12),
                child: ExcludeSemantics(child: _CheckBox(checked: true)),
              )
            else if (onDone != null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Semantics(
                  button: true,
                  label: 'Mark $name ${row._watering ? 'watered' : 'fed'}',
                  onTap: onDone,
                  excludeSemantics: true,
                  child: InkResponse(
                    key: DueRow.doneKeyFor(row.plant.uuid, row._type),
                    onTap: onDone,
                    radius: 26,
                    child: const SizedBox.square(
                      dimension: 48,
                      child: Center(child: _CheckBox(checked: false)),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The 40-pt rounded box: empty with a faint check, or filled when done.
class _CheckBox extends StatelessWidget {
  const _CheckBox({required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: checked ? cs.primary : ext.surface2,
        borderRadius: BorderRadius.circular(AppSpacing.rTileMd - 1),
        border: Border.all(color: checked ? cs.primary : ext.line2, width: 1.5),
      ),
      child: Icon(
        LucideIcons.check,
        size: 18,
        color: checked ? cs.onPrimary : cs.primary,
      ),
    );
  }
}
