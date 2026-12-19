import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/api_image.dart';
import '../models/my_plant.dart';
import '../providers.dart';
import 'plant_grid_card.dart';

/// How many due rows the list shows; "See all" opens the rest.
const needsCareRowLimit = 3;

/// "1 day late", "3 days late".
String lateLabel(int days) => '$days ${days == 1 ? "day" : "days"} late';

/// "Water 2 plants" — the due waterings not yet logged.
String waterSummaryTitle(int count) =>
    'Water $count ${count == 1 ? "plant" : "plants"}';

/// "Peace lily (1 day late) · Monstera".
String waterSummaryNames(List<DueItem> items) => items
    .map(
      (i) => i.lateDays > 0
          ? '${i.plant.commonName} (${lateLabel(i.lateDays)})'
          : i.plant.commonName,
    )
    .join(' · ');

/// "Needs care today" (mockup frame 1): the summary card, then up to
/// [needsCareRowLimit] rows each with a one-tap Watered. [items] are the
/// due waterings, logged-but-unconfirmed ones included (they show
/// "Watered ✓" until the server moves the date).
class NeedsCareStrip extends StatelessWidget {
  const NeedsCareStrip({super.key, required this.items, required this.onOpen});

  final List<DueItem> items;

  /// Opens the care list (the summary card's tap).
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final open = [
      for (final i in items)
        if (!i.task.awaitingServer) i,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (open.isNotEmpty) ...[
          _SummaryCard(items: open, onTap: onOpen),
          const SizedBox(height: AppSpacing.sm),
        ],
        for (final item in items.take(needsCareRowLimit)) ...[
          _DueRow(key: ValueKey('due-${item.plant.uuid}'), item: item),
          const SizedBox(height: AppSpacing.sm),
        ],
      ],
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.items, required this.onTap});

  final List<DueItem> items;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(20);
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: radius, boxShadow: ext.shadow1),
      child: Material(
        color: cs.primary,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: cs.onPrimary.withValues(alpha: 0.10),
          highlightColor: cs.onPrimary.withValues(alpha: 0.06),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: cs.onPrimary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    LucideIcons.droplet,
                    size: 18,
                    color: cs.onPrimary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        waterSummaryTitle(items.length),
                        style: AppTypography.bodyLg.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                          color: cs.onPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        waterSummaryNames(items),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySm.copyWith(
                          color: cs.onPrimary.withValues(alpha: 0.82),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Icon(LucideIcons.chevronRight, size: 18, color: cs.onPrimary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DueRow extends StatelessWidget {
  const _DueRow({super.key, required this.item});

  final DueItem item;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final plant = item.plant;
    final late = item.lateDays > 0;
    return Container(
      // 7 + the Watered button's 44 pt hit area + 7: the card keeps its
      // height around the 40 pt thumbnail.
      padding: const EdgeInsets.fromLTRB(9, 7, 10, 7),
      decoration: ext.cardDecoration(
        radius: AppSpacing.rMd,
        borderColor: ext.line,
        borderWidth: 1,
        shadow: const [],
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.rTileSm),
            child: SizedBox(
              width: 40,
              height: 40,
              child: plant.photoUrl == null
                  ? PlantAccentTile(uuid: plant.uuid)
                  : ApiImage(
                      url: plant.photoUrl!,
                      fit: BoxFit.cover,
                      placeholder: (_, _) => photoPlaceholder(context),
                      errorWidget: (_, _, _) => photoPlaceholder(context),
                    ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  plant.commonName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.body.copyWith(
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  late
                      ? 'Water · ${lateLabel(item.lateDays)}'
                      : 'Water · due today',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.meta.copyWith(
                    color: late ? ext.berry : ext.ink3,
                    fontWeight: late ? FontWeight.w500 : null,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _WateredButton(item: item),
        ],
      ),
    );
  }
}

/// One tap logs a watering through the outbox. It turns into "Watered ✓"
/// at the tap and stays so while the action waits for the server; a write
/// that cannot be queued (signed out) turns it back and says so.
///
/// Press: dims and scales to 0.96 in 100 ms, no overshoot (a routine,
/// several-times-a-session action); reduced motion keeps the dim only. The
/// label cross-fades in 150 ms. A light haptic marks the log.
class _WateredButton extends ConsumerStatefulWidget {
  const _WateredButton({required this.item});

  final DueItem item;

  @override
  ConsumerState<_WateredButton> createState() => _WateredButtonState();
}

class _WateredButtonState extends ConsumerState<_WateredButton> {
  bool _sent = false;
  bool _pressed = false;

  bool get _done => _sent || widget.item.task.awaitingServer;

  @override
  void didUpdateWidget(_WateredButton old) {
    super.didUpdateWidget(old);
    // A new due date (the server moved it) is a new task to water.
    if (old.item.task.due != widget.item.task.due) _sent = false;
  }

  void _water() {
    final messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(HapticFeedback.lightImpact());
    setState(() => _sent = true);
    try {
      unawaited(
        ref
            .read(myPlantsOutboxProvider)
            .logCare(widget.item.plant.uuid, CareType.watering),
      );
    } catch (e) {
      debugPrint('[MY_PLANTS] Watered failed: ${e.runtimeType}');
      setState(() => _sent = false);
      messenger?.showSnackBar(
        const SnackBar(content: Text("Couldn't save that. Try again.")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final done = _done;
    final radius = BorderRadius.circular(11);
    final label = done
        ? Text(
            'Watered ✓',
            key: const ValueKey('done'),
            style: AppTypography.bodySm.copyWith(
              fontWeight: FontWeight.w600,
              color: cs.onPrimary,
            ),
          )
        : Row(
            key: const ValueKey('rest'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.check, size: 15, color: cs.primary),
              const SizedBox(width: 6),
              Text(
                'Watered',
                style: AppTypography.bodySm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: cs.primary,
                ),
              ),
            ],
          );
    return Semantics(
      button: true,
      enabled: !done,
      child: GestureDetector(
        key: ValueKey('watered-${widget.item.plant.uuid}'),
        behavior: HitTestBehavior.opaque,
        onTapDown: done ? null : (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: done ? null : _water,
        // A 44 pt hit area around the 34 pt button.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: AnimatedScale(
              scale: _pressed && !reduce ? 0.96 : 1,
              duration: const Duration(milliseconds: 100),
              curve: Curves.easeOut,
              child: AnimatedOpacity(
                opacity: _pressed ? 0.75 : 1,
                duration: const Duration(milliseconds: 100),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  constraints: const BoxConstraints(
                    minHeight: 34,
                    minWidth: 44,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: done ? cs.primary : ext.surface2,
                    borderRadius: radius,
                    border: Border.all(color: done ? cs.primary : ext.line2),
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 150),
                    child: label,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
