import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../scan/capture_steps.dart';
import '../../scan/scan_job_api.dart';
import '../home_keys.dart';
import '../home_motion.dart';

/// "Something look off?": the way into a health check, with the
/// identify-only row under it on the same card. It sits below Today's hero
/// and stands in for the shell's floating button, which is hidden on Home.
class CheckRow extends ConsumerWidget {
  const CheckRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    Widget row({
      required Key key,
      required IconData icon,
      required String title,
      required VoidCallback onTap,
      Widget? under,
    }) => InkWell(
      key: key,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(icon, size: homeIconSize(context, 20), color: cs.tertiary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppTypography.uiLabel.copyWith(
                        color: cs.onSurface,
                      ),
                    ),
                    ?under,
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(LucideIcons.chevronRight, size: 18, color: ext.ink3),
            ],
          ),
        ),
      ),
    );
    return HomeRaised(
      radius: homeRadiusLg,
      child: Material(
        color: homeCard(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(homeRadiusLg),
          side: BorderSide(color: homeLine(context)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            row(
              key: homeCheckPlantKey,
              icon: LucideIcons.stethoscope,
              title: 'Something look off?',
              under: const AllowanceLine(align: TextAlign.start),
              onTap: () => context.push(AppRoutes.camera),
            ),
            Divider(
              height: 1,
              thickness: 1,
              indent: 16,
              endIndent: 16,
              color: homeLine(context),
            ),
            row(
              key: homeJustIdentifyKey,
              icon: LucideIcons.search,
              title: 'Just identify a plant',
              onTap: () => context.push('${AppRoutes.camera}?mode=identify'),
            ),
          ],
        ),
      ),
    );
  }
}

/// "N checks left today", from the server's allowance. Takes no space while
/// it loads, when signed out, or when it can't be read.
class AllowanceLine extends ConsumerWidget {
  const AllowanceLine({super.key, this.align = TextAlign.center});

  final TextAlign align;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowance = ref.watch(scanAllowanceProvider).asData?.value;
    if (allowance == null) return const SizedBox.shrink();
    final n = allowance.remainingFor(ScanMode.diagnose);
    final text = n > 0
        ? '$n check${n == 1 ? '' : 's'} left today'
        : allowance.isPremium
        ? 'More checks at ${allowance.resetsAtLabel}'
        : 'No checks left today · Go premium for '
              '${allowance.premiumDiagnoseLimit}';
    return Text(
      text,
      textAlign: align,
      style: AppTypography.bodySm.copyWith(color: context.canopy.ink2),
    );
  }
}
