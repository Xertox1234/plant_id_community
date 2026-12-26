import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_accents.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../models/event.dart';
import '../utils/event_dates.dart';
import 'event_cover.dart';
import 'event_parts.dart';

/// One date in the list. The whole card opens it, and is one button to a screen
/// reader.
class EventCard extends StatelessWidget {
  const EventCard({
    super.key,
    required this.card,
    required this.now,
    required this.viewerZone,
    required this.onTap,
    this.hosting = false,
  });

  final DateCard card;
  final DateTime now;
  final String? viewerZone;
  final VoidCallback onTap;

  /// Whether the viewer hosts it.
  final bool hosting;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final event = card.event;
    final note = card.note;
    final off = card.cancelled;
    final attending = !off && card.myReply == Reply.attending;
    final time = cardTime(card, event, now: now, viewerZone: viewerZone);
    final city = [event.city, event.region].where((s) => s.isNotEmpty);
    final place = event.isOnline
        ? const ['Online']
        : [
            if (city.isNotEmpty) city.join(', '),
            if (event.venueName.isNotEmpty) event.venueName,
          ];
    final count = '${card.attendingCount} attending';

    final small = AppTypography.bodySm.copyWith(color: canopy.ink2);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            text: time,
            children: [
              if (note.isNotEmpty && !off)
                TextSpan(
                  text: ' · $note',
                  style: TextStyle(color: canopy.statusWarn),
                ),
            ],
          ),
          style: small.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 3),
        Text(
          event.title,
          style: AppTypography.h3.copyWith(
            color: off ? canopy.ink2 : Theme.of(context).colorScheme.onSurface,
            decoration: off ? TextDecoration.lineThrough : null,
          ),
        ),
        if (place.isNotEmpty) ...[
          const SizedBox(height: 8),
          Line(
            icon: event.isOnline ? LucideIcons.video : LucideIcons.mapPin,
            text: place.join(' · '),
            style: AppTypography.bodySm,
          ),
        ],
        const SizedBox(height: 6),
        Row(
          children: [
            Face(
              username: event.host.username,
              avatarUrl: event.host.avatarUrl,
              size: 16,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                event.host.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: small,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (off)
              CanopyChip(
                label: 'Cancelled',
                tone: Theme.of(context).colorScheme.error,
                icon: LucideIcons.calendarX2,
              ),
            if (attending)
              CanopyChip(
                label: 'Attending',
                tone: canopy.statusOk,
                icon: LucideIcons.check,
              ),
            if (!off && hosting)
              CanopyChip(label: 'Hosting', tone: canopy.ink2),
            if (!off || note.isNotEmpty) Text(off ? note : count, style: small),
          ],
        ),
      ],
    );

    // Beside words this large, the photo would leave them no room.
    final above = textScaleOf(context) > 1.4;
    final photo = EventCover(
      url: event.coverUrl,
      categorySlug: event.category.slug,
      width: above ? null : 84,
      height: above ? 110 : 84,
      radius: AppSpacing.rSm,
      muted: off,
      iconSize: 30,
    );
    return Semantics(
      container: true,
      button: true,
      label: [
        off ? 'Cancelled: ${event.title}' : event.title,
        time,
        if (note.isNotEmpty) note,
        ...place,
        hosting ? 'hosted by you' : 'hosted by ${event.host.username}',
        if (attending) 'you’re attending',
        if (!off) count,
      ].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: CanopyCard(
        onTap: onTap,
        padding: const EdgeInsets.all(14),
        child: above
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [photo, const SizedBox(height: 12), words],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: words),
                  const SizedBox(width: 12),
                  photo,
                ],
              ),
      ),
    );
  }
}
