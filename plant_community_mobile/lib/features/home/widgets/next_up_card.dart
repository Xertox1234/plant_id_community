import '../../../core/theme/canopy_palette.dart';
import '../../my_plants/species_art.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/data/my_plants_view.dart';
import '../../my_plants/models/my_plant.dart' show dueLabel;
import '../../my_plants/widgets/log_care.dart';
import '../../my_plants/widgets/plant_tile.dart';
import '../home_motion.dart';

/// Home's hero on a day with nothing due: the plant whose care comes next,
/// with its photo and a way to log that care early. A plant without a photo
/// gets a way to take one in the photo's place.
class NextUpCard extends ConsumerWidget {
  const NextUpCard({
    super.key,
    required this.next,
    required this.now,
    this.first = true,
    this.logged = false,
    this.onLog,
    this.onUndo,
  });

  final DueCare next;
  final DateTime now;

  /// Whether this is the soonest care: only that card's chip says "Next up".
  final bool first;

  /// The care was logged from this card: the button says so and is done.
  final bool logged;

  /// Called when the care is logged from this card, and when that log is
  /// undone.
  final VoidCallback? onLog;
  final VoidCallback? onUndo;

  static const chipKey = Key('home-next-chip');
  static const logKey = Key('home-next-log');
  static const takePhotoKey = Key('home-next-take-photo');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final plant = next.plant;
    final watering = next.task.taskType == 'watering';
    final name = PlantTile.nameOf(plant);
    final latin = plant.scientificName.trim();
    final days = watering
        ? plant.care.wateringDays
        : plant.care.fertilizingDays;
    final when = dueLabel(next.task.scheduledDate, now);
    final hasPhoto = (plant.photoUrl ?? '').trim().isNotEmpty;
    // A plant with no photo still gets the picture layout when its species
    // has a bundled drawing; the prompt to add its own photo stays.
    final art = hasPhoto
        ? null
        : speciesArtAsset(
            plant.scientificName,
            dark: Theme.of(context).brightness == Brightness.dark,
          );
    final hasPicture = hasPhoto || art != null;
    void open() => context.push(myPlantPath(plant.uuid));

    // Beside the name at normal text sizes; under it when text is large.
    final inline =
        hasPicture && MediaQuery.textScalerOf(context).scale(1) <= 1.25;
    // What the lines under the name leave free for the button.
    final buttonRoom = MediaQuery.textScalerOf(context).scale(150);
    // Tonal, not filled: nothing is due, this is the early option. The due
    // cards keep the filled button.
    final button = FilledButton.tonalIcon(
      key: logKey,
      // The theme draws every FilledButton in primary, tonal
      // included, so the quiet colours are set here.
      style: FilledButton.styleFrom(
        backgroundColor: ext.surface3,
        foregroundColor: cs.onSurface,
        disabledBackgroundColor: ext.surface3,
        disabledForegroundColor: cs.onSurface,
        side: BorderSide(color: cs.primary.withValues(alpha: 0.45)),
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        shape: const StadiumBorder(),
        textStyle: AppTypography.buttonSm,
      ),
      onPressed: logged
          ? null
          : () {
              logDueCare(context, ref, next, onUndo: onUndo);
              onLog?.call();
            },
      icon: Icon(
        logged
            ? LucideIcons.check
            : watering
            ? LucideIcons.droplet
            : LucideIcons.sprout,
        size: homeIconSize(context, 16),
        color: cs.tertiary,
      ),
      label: Text(
        logged
            ? (watering ? 'Watered' : 'Fed')
            : (watering ? 'Water early' : 'Feed early'),
      ),
    );
    final chip = _Chip(label: first ? 'Next up · ${when.toLowerCase()}' : when);
    return HomeRaised(
      key: ValueKey('next-${plant.uuid}-${next.task.taskType}'),
      radius: homeRadiusXl,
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
              if (hasPicture)
                AspectRatio(
                  aspectRatio: 16 / 10,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeSemantics(
                        child: art == null
                            ? PlantPhoto(plant: plant)
                            : _ArtBand(asset: art),
                      ),
                      Positioned(left: 18, top: 14, child: chip),
                    ],
                  ),
                ),
              // With no photo the name leads, on a tinted band where the
              // photo would be.
              // With a picture the early button sits at the right of the
              // lines under the name: on a row of its own it left an empty
              // band across the card. The name keeps the full width.
              Stack(
                children: [
                  Semantics(
                    button: true,
                    label:
                        '$name, ${watering ? 'watering' : 'feeding'} '
                        '${when.toLowerCase()}',
                    onTap: open,
                    excludeSemantics: true,
                    child: hasPicture
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTypography.h2.copyWith(
                                    color: cs.onSurface,
                                  ),
                                ),
                                // Room for the early button at their right, and
                                // at least its height, so it never meets the name.
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: inline ? 52 : 0,
                                  ),
                                  child: Padding(
                                    padding: EdgeInsets.only(
                                      right: inline ? buttonRoom : 0,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (latin.isNotEmpty && latin != name)
                                          Text(
                                            latin,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppTypography.bodySm
                                                .copyWith(
                                                  color: ext.ink2,
                                                  fontStyle: FontStyle.italic,
                                                ),
                                          ),
                                        if (days != null && days > 0)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              top: 4,
                                            ),
                                            child: Text(
                                              '${watering ? 'Water' : 'Feed'} '
                                              '${days == 1 ? 'every day' : 'every $days days'}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTypography.meta
                                                  .copyWith(color: ext.ink2),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : _LeafBand(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                18,
                                14,
                                18,
                                18,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  chip,
                                  const SizedBox(height: 44),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        name,
                                        maxLines: 2,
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
                                          padding: const EdgeInsets.only(
                                            top: 4,
                                          ),
                                          child: Text(
                                            '${watering ? 'Water' : 'Feed'} '
                                            '${days == 1 ? 'every day' : 'every $days days'}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppTypography.meta.copyWith(
                                              color: ext.ink2,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  if (inline) Positioned(right: 18, bottom: 0, child: button),
                ],
              ),
              if (!hasPhoto)
                _PhotoPrompt(
                  onCheck: plant.pendingRescans.isNotEmpty
                      ? null
                      : () => context.push(
                          '${AppRoutes.camera}?mode=diagnose'
                          '&plant=${plant.uuid}',
                        ),
                ),
              if (inline)
                const SizedBox(height: 16)
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                  child: Align(alignment: Alignment.centerRight, child: button),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A species drawing as the hero picture: drawn at four fifths of the band
/// and sat on its bottom edge, so the chip in the top corner clears the
/// leaves. The rest of the band is the drawing's own paper, taken from its
/// empty top-left corner, and the drawing's edges fade into it.
class _ArtBand extends StatelessWidget {
  const _ArtBand({required this.asset});

  final String asset;

  @override
  Widget build(BuildContext context) {
    final surface = context.canopy.surface3;
    Widget image({
      required BoxFit fit,
      Alignment alignment = Alignment.center,
    }) => Image.asset(
      asset,
      fit: fit,
      alignment: alignment,
      excludeFromSemantics: true,
      errorBuilder: (context, _, _) => ColoredBox(color: surface),
    );
    Shader fade(Rect rect, {required bool across}) => LinearGradient(
      begin: across ? Alignment.centerLeft : Alignment.topCenter,
      end: across ? Alignment.centerRight : Alignment.bottomCenter,
      colors: const [
        Color(0x00000000),
        Color(0xFF000000),
        Color(0xFF000000),
        Color(0x00000000),
      ],
      stops: across ? const [0, 0.14, 0.86, 1] : const [0, 0.16, 1, 1],
    ).createShader(rect);
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Transform.scale(
            scale: 8,
            alignment: Alignment.topLeft,
            child: image(fit: BoxFit.cover, alignment: Alignment.topLeft),
          ),
          FractionallySizedBox(
            alignment: Alignment.bottomCenter,
            widthFactor: 0.8,
            heightFactor: 0.8,
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (rect) => fade(rect, across: true),
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => fade(rect, across: false),
                child: image(fit: BoxFit.cover),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The band a photo-less plant's name sits on: a tinted field with drawn
/// leaf, never a photograph, because any photo here would read as this
/// plant's own. The leaf sits wholly inside the band, on the right, clear
/// of the name and of the chip at large text.
class _LeafBand extends StatelessWidget {
  const _LeafBand({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    Widget leaf(double size, double turns, double alpha) => RotationTransition(
      turns: AlwaysStoppedAnimation(turns),
      child: Icon(
        LucideIcons.leaf,
        size: size,
        color: cs.primary.withValues(alpha: alpha),
      ),
    );
    return ColoredBox(
      color: ext.surface3,
      child: Stack(
        children: [
          Positioned(
            right: 20,
            top: 14,
            child: ExcludeSemantics(child: leaf(64, -0.03, 0.22)),
          ),
          child,
        ],
      ),
    );
  }
}

/// Under a photo-less plant's name: the way to give it a photo, which is a
/// health check. One row, so the card keeps a single button.
class _PhotoPrompt extends StatelessWidget {
  const _PhotoPrompt({required this.onCheck});

  /// Null while a check of this plant is already running.
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final running = onCheck == null;
    return InkWell(
      key: running ? null : NextUpCard.takePhotoKey,
      onTap: onCheck,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 14, 4),
          child: Row(
            children: [
              Icon(
                running ? LucideIcons.loader : LucideIcons.camera,
                size: homeIconSize(context, 20),
                color: cs.tertiary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      running ? 'Health check in progress' : 'Add its photo',
                      style: AppTypography.uiLabel.copyWith(
                        color: cs.onSurface,
                      ),
                    ),
                    if (!running)
                      Text(
                        'A health check. Uses one of today\'s checks.',
                        style: AppTypography.bodySm.copyWith(color: ext.ink2),
                      ),
                  ],
                ),
              ),
              if (!running) ...[
                const SizedBox(width: 8),
                Icon(LucideIcons.chevronRight, size: 18, color: ext.ink3),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// "Next up · tomorrow": quieter than the due chip, which is on clay.
class _Chip extends StatelessWidget {
  const _Chip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // The screen's accent: pollen, the one warm colour on a green page.
    final fill = dark ? CanopyRamp.pollen : CanopyTileTone.pollen.colors.first;
    return DecoratedBox(
      key: NextUpCard.chipKey,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          label,
          maxLines: 1,
          style: AppTypography.uiLabel.copyWith(
            color: dark ? CanopyRamp.abyss : cs.onSurface,
          ),
        ),
      ),
    );
  }
}
