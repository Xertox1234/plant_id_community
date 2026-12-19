import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../data/pending_overlay.dart' show dayOffset;
import '../models/my_plant.dart';
import 'health_chip_picker.dart' show healthLabelFor;
import 'plant_grid_card.dart' show healthDotColor;

/// "Health over time" (mockup frame 2), newest first: the re-scans still
/// waiting for a decision as dashed tiles with Keep and Dismiss, then the
/// history, each labelled "scan" or "you".
///
/// The tiles show a status mark, not the scan's photo: a health entry holds
/// only its scan id, and which photo role a scan stored is not known here.
class HealthHistoryStrip extends StatelessWidget {
  const HealthHistoryStrip({
    super.key,
    required this.pending,
    required this.history,
    required this.today,
    required this.onKeep,
    required this.onDismiss,
  });

  final List<PendingRescan> pending;
  final List<HealthEntry> history;
  final DateTime today;
  final ValueChanged<String> onKeep;
  final ValueChanged<String> onDismiss;

  static const _tileWidth = 118.0;
  static const _pendingWidth = 150.0;

  @override
  Widget build(BuildContext context) {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final entries = [...history]
      ..sort((a, b) => (b.at ?? epoch).compareTo(a.at ?? epoch));
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final p in pending) ...[
            _PendingTile(
              key: ValueKey('rescan-${p.scanUuid}'),
              rescan: p,
              today: today,
              width: _pendingWidth,
              onKeep: () => onKeep(p.scanUuid),
              onDismiss: () => onDismiss(p.scanUuid),
            ),
            const SizedBox(width: 10),
          ],
          for (final (i, h) in entries.indexed) ...[
            if (i > 0) const SizedBox(width: 10),
            _HistoryTile(entry: h, width: _tileWidth),
          ],
        ],
      ),
    );
  }
}

String _day(DateTime? at, DateTime today) {
  if (at == null) return '—';
  if (dayOffset(at, today) == 0) return 'Today';
  return DateFormat('MMM d').format(at.toLocal());
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.entry, required this.width});

  final HealthEntry entry;
  final double width;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final who = entry.source == 'manual' ? 'you' : 'scan';
    final label = healthLabelFor(entry.status) ?? 'Healthy';
    final at = entry.at;
    final day = at == null ? '—' : DateFormat('MMM d').format(at.toLocal());
    final dot = healthDotColor(entry.status, ext);
    return _TileShell(
      width: width,
      border: Border.all(color: ext.line),
      top: Center(
        child: Icon(
          who == 'you' ? LucideIcons.check : LucideIcons.scanLine,
          size: 22,
          color: dot,
        ),
      ),
      topColor: Color.alphaBlend(dot.withValues(alpha: 0.14), ext.surface2),
      body: [
        Text(
          '$day · $who',
          style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
        ),
        const SizedBox(height: 3),
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(shape: BoxShape.circle, color: dot),
            ),
            const SizedBox(width: 5),
            Flexible(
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
    );
  }
}

class _PendingTile extends StatelessWidget {
  const _PendingTile({
    super.key,
    required this.rescan,
    required this.today,
    required this.width,
    required this.onKeep,
    required this.onDismiss,
  });

  final PendingRescan rescan;
  final DateTime today;
  final double width;
  final VoidCallback onKeep;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final id = rescan.scanUuid;
    return CustomPaint(
      foregroundPainter: _DashedBorder(color: ext.clay),
      child: _TileShell(
        width: width,
        top: Center(
          child: Icon(LucideIcons.scanLine, size: 22, color: ext.clay),
        ),
        topColor: Color.alphaBlend(
          ext.clay.withValues(alpha: 0.12),
          ext.surface2,
        ),
        body: [
          Text(
            '${_day(rescan.createdAt, today)} · new scan',
            style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
          ),
          const SizedBox(height: 3),
          Text(
            'Keep or dismiss',
            style: AppTypography.meta.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: ext.clay,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          FilledButton(
            key: ValueKey('rescan-keep-$id'),
            onPressed: onKeep,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(44),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('Keep'),
          ),
          const SizedBox(height: 6),
          TextButton(
            key: ValueKey('rescan-dismiss-$id'),
            onPressed: onDismiss,
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(44),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              foregroundColor: cs.onSurfaceVariant,
            ),
            child: const Text('Dismiss'),
          ),
        ],
      ),
    );
  }
}

/// A history tile: a coloured top band and a text body on the card fill.
class _TileShell extends StatelessWidget {
  const _TileShell({
    required this.width,
    required this.top,
    required this.topColor,
    required this.body,
    this.border,
  });

  final double width;
  final Widget top;
  final Color topColor;
  final List<Widget> body;
  final BoxBorder? border;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Container(
      width: width,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: border,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: ext.gradCard,
          stops: ext.gradCardStops,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 64,
            child: ColoredBox(color: topColor, child: top),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(9, 7, 9, 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: body,
            ),
          ),
        ],
      ),
    );
  }
}

/// The pending tile's 1.5 pt dashed clay edge.
class _DashedBorder extends CustomPainter {
  _DashedBorder({required this.color});

  final Color color;

  static const _dash = 5.0;
  static const _gap = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          const Radius.circular(16),
        ).deflate(0.75),
      );
    for (final PathMetric metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + _dash), paint);
        d += _dash + _gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color;
}
