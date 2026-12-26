import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../forum/services/forum_link_launcher.dart' show openableForumLink;
import '../../forum/widgets/forum_style.dart';
import '../models/event.dart';
import 'event_parts.dart';

/// What the event is called, its category and who hosts it.
class EventTitle extends StatelessWidget {
  const EventTitle(this.event, {super.key});

  final EventDetail event;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final host = event.host;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            event.title,
            // An h1 this large breaks words in two.
            style:
                (textScaleOf(context) > 1.4
                        ? AppTypography.h2
                        : AppTypography.h1)
                    .copyWith(color: ink),
          ),
        ),
        const SizedBox(height: 8),
        MergeSemantics(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Text(
                '${event.category.name}, hosted by',
                style: AppTypography.body.copyWith(color: context.canopy.ink2),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Face(username: host.username, avatarUrl: host.avatarUrl),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      host.username,
                      style: AppTypography.body.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What the host wrote, as typed, and their website. Nothing if there is
/// neither.
class EventAbout extends StatelessWidget {
  const EventAbout(this.event, {super.key, required this.onLink});

  final EventDetail event;
  final ValueChanged<Uri> onLink;

  @override
  Widget build(BuildContext context) {
    final paragraphs = event.description
        .split(RegExp(r'\n\s*\n'))
        .map((text) => text.trim())
        .where((text) => text.isNotEmpty);
    final website = openableForumLink(event.externalUrl);
    if (paragraphs.isEmpty && website == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ForumSectionHeader('About'),
        for (final text in paragraphs)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              text,
              style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
            ),
          ),
        if (website != null)
          UnderlinedButton(
            label: website.host,
            isLink: true,
            onTap: () => onLink(website),
          ),
        const SizedBox(height: 6),
      ],
    );
  }
}
