import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/green_thumb_extension.dart';

/// Small pill for My Plants' sync state: "Offline" while the mirror is served
/// from the phone's cache, "Syncing…" while a change of the owner's is not
/// yet in the mirror, nothing when both are settled.
///
/// Offline wins: a change made offline is also unsynced, and "Offline" is
/// the reason it waits.
class SyncBadge extends StatelessWidget {
  const SyncBadge({super.key, required this.offline, required this.syncing});

  final bool offline;
  final bool syncing;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final IconData icon;
    final String label;
    if (offline) {
      icon = LucideIcons.cloudOff;
      label = 'Offline';
    } else if (syncing) {
      icon = LucideIcons.refreshCw;
      label = 'Syncing…';
    } else {
      return const SizedBox.shrink();
    }

    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: ext.ink3.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppSpacing.rXs),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: ext.ink2),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: ext.ink2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
