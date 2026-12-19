import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/routing/main_shell.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../scan/capture_steps.dart';
import '../../scan/scan_job_api.dart';
import '../home_keys.dart';
import '../home_motion.dart';

/// "Something look off?": the way into a health check at the foot of Today,
/// with the identify-only link under it.
///
/// The row stops short of the screen's right edge, where the shell's
/// floating button sits; it assumes the page pads by `padScreen`.
class CheckRow extends ConsumerWidget {
  const CheckRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final inset = math.max(0.0, MainShell.fabClearance + 2 - ext.padScreen);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(right: inset),
          child: Material(
            color: ext.surface2,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(homeRadiusLg),
              side: BorderSide(color: ext.line),
            ),
            child: InkWell(
              key: homeCheckPlantKey,
              onTap: () => context.push(AppRoutes.camera),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.stethoscope,
                        size: 20,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Something look off?',
                              style: AppTypography.uiLabel.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                            const AllowanceLine(align: TextAlign.start),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(LucideIcons.chevronRight, size: 18, color: ext.ink3),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        TextButton(
          key: homeJustIdentifyKey,
          style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
          onPressed: () => context.push('${AppRoutes.camera}?mode=identify'),
          child: const Text('Just identify a plant'),
        ),
      ],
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
