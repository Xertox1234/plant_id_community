import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../models/models.dart';

/// Earned badges as a wrap of chips (todo 348 on the server; todo 341 wave
/// 4 here). Shared by the forum home's season card and the public
/// profile. Each chip's tooltip is the badge's description; the semantics
/// label carries both. Renders nothing for an empty list.
class ForumBadgeChips extends StatelessWidget {
  const ForumBadgeChips({super.key, required this.badges});

  final List<ForumBadge> badges;

  @override
  Widget build(BuildContext context) {
    if (badges.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      children: [
        for (final badge in badges)
          Semantics(
            label: badge.description.isNotEmpty
                ? '${badge.name} badge: ${badge.description}'
                : '${badge.name} badge',
            excludeSemantics: true,
            child: Tooltip(
              message: badge.description.isNotEmpty
                  ? badge.description
                  : badge.name,
              child: Chip(
                avatar: Icon(
                  LucideIcons.award,
                  size: 18,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
                label: Text(badge.name),
                backgroundColor: theme.colorScheme.secondaryContainer,
                labelStyle: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                ),
                side: BorderSide.none,
              ),
            ),
          ),
      ],
    );
  }
}
