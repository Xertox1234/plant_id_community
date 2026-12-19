import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/api_image.dart';
import '../../scan/capture_steps.dart';
import '../../scan/scan_job_api.dart';
import '../../scan/widgets/short_scan_card.dart' show DashedBorderPainter;
import '../models/my_plant.dart';
import '../my_plants_constants.dart';
import 'health_chip.dart';

/// The roles a scan's cover photo is taken from, in the server's
/// `COVER_PHOTO_ORDER` (`apps/plant_identification/api/scan_serializers.py`).
/// Not [CaptureRole.values], whose order differs.
const scanCoverRoles = [
  CaptureRole.whole,
  CaptureRole.leaf,
  CaptureRole.problem,
  CaptureRole.flower,
];

/// "Health over time", newest first, scrolling sideways: the re-scans still
/// waiting for keep or dismiss (dashed, they open the scan's result), then
/// each health change, a scan's with its photo and a hand edit's with a
/// check and "you".
class HealthHistoryStrip extends StatelessWidget {
  const HealthHistoryStrip({
    super.key,
    required this.pending,
    required this.history,
    required this.now,
    required this.onOpenScan,
  });

  final List<PendingRescan> pending;
  final List<HealthEntry> history;
  final DateTime now;
  final ValueChanged<String> onOpenScan;

  static const tileWidth = 118.0;

  String _day(DateTime? at) {
    if (at == null) return '';
    final local = at.toLocal();
    if (daysUntil(at, now) == 0) return 'Today';
    return DateFormat('MMM d').format(local);
  }

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      for (final r in pending)
        _Tile(
          key: ValueKey('pending-${r.scanUuid}'),
          scanUuid: r.scanUuid,
          date: [
            _day(r.createdAt),
            'new scan',
          ].where((s) => s.isNotEmpty).join(' · '),
          pending: true,
          onTap: () => onOpenScan(r.scanUuid),
        ),
      for (final h in history)
        _Tile(
          scanUuid: h.scanUuid,
          date: [
            _day(h.at),
            h.scanUuid == null ? 'you' : 'scan',
          ].where((s) => s.isNotEmpty).join(' · '),
          status: h.status,
        ),
    ];
    // A Row in a horizontal scroll view, not a fixed-height list: the tiles
    // grow with large text and share the tallest one's height.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < tiles.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              tiles[i],
            ],
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.scanUuid,
    required this.date,
    this.status,
    this.pending = false,
    this.onTap,
  });

  final String? scanUuid;
  final String date;

  /// Null for a pending re-scan.
  final String? status;
  final bool pending;
  final VoidCallback? onTap;

  static const _radius = 16.0;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final s = status;
    final label = s == null ? null : healthHistoryLabels[s] ?? s;
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            date,
            style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
          ),
          const SizedBox(height: 3),
          if (pending)
            Text(
              'Keep or dismiss',
              style: AppTypography.meta.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: ext.clay,
              ),
            )
          else if (label != null)
            Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: healthColorOf(s!, ext),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    style: AppTypography.meta.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
    final id = scanUuid;
    final card = SizedBox(
      width: HealthHistoryStrip.tileWidth,
      child: Material(
        color: ext.surface2,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_radius),
          side: pending ? BorderSide.none : BorderSide(color: ext.line),
        ),
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 74,
                child: id == null
                    ? _IconTile(icon: LucideIcons.check, color: ext.leaf)
                    : ScanCoverPhoto(scanUuid: id),
              ),
              body,
            ],
          ),
        ),
      ),
    );
    final semantics = [date, ?(pending ? 'Keep or dismiss' : label)].join(', ');
    if (!pending) {
      return Semantics(label: semantics, excludeSemantics: true, child: card);
    }
    return Semantics(
      button: true,
      label: '$semantics. Open the scan',
      onTap: onTap,
      excludeSemantics: true,
      child: CustomPaint(
        foregroundPainter: DashedBorderPainter(
          color: ext.clay,
          radius: _radius,
          stroke: 1.5,
        ),
        child: card,
      ),
    );
  }
}

/// A scan's photo through [ApiImage], trying each of [scanCoverRoles] in
/// turn (a scan has only the roles it was taken with), then a scan icon.
class ScanCoverPhoto extends ConsumerWidget {
  const ScanCoverPhoto({super.key, required this.scanUuid});

  final String scanUuid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(scanJobApiProvider);
    final ext = context.canopy;
    Widget fallback() => _IconTile(icon: LucideIcons.scanLine, color: ext.ink3);
    Widget from(int i) {
      if (i >= scanCoverRoles.length) return fallback();
      return ApiImage(
        url: api.photoUrl(scanUuid, scanCoverRoles[i]),
        fit: BoxFit.cover,
        placeholder: (_, _) => ColoredBox(color: ext.surface3),
        errorWidget: (_, _, _) => from(i + 1),
      );
    }

    return from(0);
  }
}

class _IconTile extends StatelessWidget {
  const _IconTile({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.canopy.surface3,
    child: Center(child: Icon(icon, size: 22, color: color)),
  );
}
