import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/clay_button.dart';
import '../home_keys.dart';
import '../home_motion.dart';
import 'check_row.dart';

/// What a visitor with no plants sees: an example photo, marked as one, and
/// the two ways to take their own.
class NewUserCard extends StatelessWidget {
  const NewUserCard({super.key});

  static const examplePhoto = 'assets/images/home_example_plant.jpg';

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Material(
      color: homeCard(context),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(homeRadiusXl),
        side: BorderSide(color: ext.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 230,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.asset(
                  examplePhoto,
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -0.4),
                  semanticLabel: 'Example: a Monstera in a living room',
                ),
                Positioned(
                  left: 14,
                  top: 14,
                  child: ExcludeSemantics(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: homeCard(context),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: ext.line),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text(
                          'Example',
                          style: AppTypography.uiLabel.copyWith(
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClayButton(
                  key: homeCheckPlantKey,
                  label: 'Check a sick plant',
                  icon: LucideIcons.stethoscope,
                  size: ClayButtonSize.medium,
                  fullWidth: true,
                  onPressed: () => context.push(AppRoutes.camera),
                ),
                const SizedBox(height: 4),
                Center(
                  child: TextButton(
                    key: homeJustIdentifyKey,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 44),
                    ),
                    onPressed: () =>
                        context.push('${AppRoutes.camera}?mode=identify'),
                    child: const Text('Just identify a plant'),
                  ),
                ),
                const AllowanceLine(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
