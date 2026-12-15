import 'package:flutter/material.dart';

import '../../../../core/constants/app_brand.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/theme/green_thumb_extension.dart';
import '../../../../shared/widgets/brand_mark.dart';
import '../../../../shared/widgets/canopy_label.dart';
import '../forum_style.dart';

/// Quiet, centred footer for the end of the forum home: the brand mark (its
/// deep-pine tile in both modes), the name, the eyebrow and a copyright line
/// whose year comes from the clock ([now] is a test seam). No links.
class ForumHomeFooter extends StatelessWidget {
  const ForumHomeFooter({super.key, this.now});

  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final year = (now ?? DateTime.now()).year;
    // One screen-reader stop of its own: on the forum home it shares a
    // ListView child with sections that have nothing tappable, and without a
    // container its Texts merged into theirs.
    return Semantics(
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandMark(size: 30),
            const SizedBox(height: AppSpacing.sm),
            Text(
              AppBrand.name,
              textAlign: TextAlign.center,
              style: forumItemTitle(context),
            ),
            const SizedBox(height: 2),
            // ink2, not the default ink3: the footer sits on the bare ground,
            // where light-mode ink3 is 3.3:1 (spec §5.1).
            CanopyLabel('The plant clinic', color: canopy.ink2),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '© $year ${AppBrand.name}',
              textAlign: TextAlign.center,
              style: forumMeta(context),
            ),
          ],
        ),
      ),
    );
  }
}
