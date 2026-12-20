import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/canopy_palette.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/data/my_plants_view.dart';
import '../../my_plants/models/my_plant.dart';
import '../../my_plants/widgets/log_care.dart';
import '../../my_plants/widgets/plant_tile.dart';
import '../home_motion.dart';

/// The care due today, one photo card per task: full width for one, a pager
/// with the next card peeking for more.
class DuePager extends ConsumerStatefulWidget {
  const DuePager({super.key, required this.due, required this.now});

  final List<DueCare> due;
  final DateTime now;

  static const dotsKey = Key('home-due-dots');
  static const chipKey = Key('home-due-chip');

  static const _maxCardHeight = 404.0;
  static const _peek = 0.82;
  static const _gap = 12.0;

  @override
  ConsumerState<DuePager> createState() => _DuePagerState();
}

class _DuePagerState extends ConsumerState<DuePager> {
  final _controller = PageController(viewportFraction: DuePager._peek);
  int _page = 0;

  @override
  void didUpdateWidget(DuePager old) {
    super.didUpdateWidget(old);
    final last = math.max(0, widget.due.length - 1);
    if (_page <= last) return;
    // A logged task left the list while a later page was showing.
    _page = last;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _controller.hasClients) _controller.jumpToPage(_page);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final due = widget.due;
    if (due.isEmpty) return const SizedBox.shrink();
    // Larger text needs a taller panel; the photo keeps its share.
    final extra =
        (MediaQuery.textScalerOf(context).scale(100) / 100 - 1).clamp(0, 1) *
        120;
    return LayoutBuilder(
      builder: (context, box) {
        final cardWidth = due.length == 1
            ? box.maxWidth
            : box.maxWidth * DuePager._peek - DuePager._gap;
        final height =
            math.min(cardWidth * 4 / 3, DuePager._maxCardHeight) + extra;
        if (due.length == 1) {
          return SizedBox(
            height: height,
            child: _DueCard(due: due.single, now: widget.now),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: height,
              child: PageView.builder(
                controller: _controller,
                padEnds: false,
                clipBehavior: Clip.none,
                itemCount: due.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(right: DuePager._gap),
                  child: _DueCard(due: due[i], now: widget.now),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _Dots(count: due.length, active: _page),
          ],
        );
      },
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.active});

  final int count;
  final int active;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final still = MediaQuery.disableAnimationsOf(context);
    return ExcludeSemantics(
      child: Row(
        key: DuePager.dotsKey,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: still ? Duration.zero : homeFade,
              curve: homeCurve,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == active ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == active ? cs.primary : ext.line2,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}

class _DueCard extends ConsumerWidget {
  const _DueCard({required this.due, required this.now});

  final DueCare due;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final plant = due.plant;
    final watering = due.task.taskType == 'watering';
    final name = PlantTile.nameOf(plant);
    final latin = plant.scientificName.trim();
    final days = watering
        ? plant.care.wateringDays
        : plant.care.fertilizingDays;
    final label = dueLabel(due.task.scheduledDate, now);
    final late = daysUntil(due.task.scheduledDate, now) < 0;
    void open() => context.push(myPlantPath(plant.uuid));

    return HomeRaised(
      radius: homeRadiusXl,
      key: ValueKey('due-${plant.uuid}-${due.task.taskType}'),
      child: Material(
        color: homeCard(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(homeRadiusXl),
          side: BorderSide(color: ext.line),
        ),
        child: InkWell(
          onTap: open,
          excludeFromSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  label:
                      '$name, ${watering ? 'watering' : 'feeding'} '
                      '${late ? label : 'due ${label.toLowerCase()}'}',
                  onTap: open,
                  excludeSemantics: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            PlantPhoto(
                              plant: plant,
                              iconScale: 0.3,
                              speciesArt: true,
                            ),
                            Positioned(
                              left: 14,
                              top: 14,
                              child: _Chip(label: label, late: late),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.h2.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                            if (latin.isNotEmpty && latin != name)
                              Text(
                                latin,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.bodySm.copyWith(
                                  color: ext.ink2,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            if (days != null && days > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  '${watering ? 'Water' : 'Feed'} '
                                  '${days == 1 ? 'every day' : 'every $days days'}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTypography.meta.copyWith(
                                    color: ext.ink3,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    shape: const StadiumBorder(),
                    textStyle: AppTypography.button,
                  ),
                  onPressed: () => logDueCare(context, ref, due),
                  icon: Icon(
                    watering ? LucideIcons.droplet : LucideIcons.sprout,
                    size: 18,
                  ),
                  // An action, never "Watered": that word is only for care that
                  // has been logged (owner, 2026-12-20).
                  label: Text(watering ? 'Log watering' : 'Log feeding'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Today" on pollen, or "2 days late" on berry.
class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.late});

  final String label;
  final bool late;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Late is berry. "Today" is the same pollen as the quiet day's "Next
    // up" chip, in both themes.
    final fill = late
        ? ext.berry
        : dark
        ? CanopyRamp.pollen
        : CanopyTileTone.pollen.colors.first;
    final ink = late
        ? ext.onClay
        : dark
        ? CanopyRamp.abyss
        : Theme.of(context).colorScheme.onSurface;
    return DecoratedBox(
      key: DuePager.chipKey,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          label,
          maxLines: 1,
          style: AppTypography.uiLabel.copyWith(color: ink),
        ),
      ),
    );
  }
}
