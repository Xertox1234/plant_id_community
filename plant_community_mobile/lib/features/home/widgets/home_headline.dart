import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';

/// Home's headline, with an optional line under it.
class HomeHeadline extends StatelessWidget {
  const HomeHeadline({super.key, required this.title, this.standfirst});

  final String title;
  final String? standfirst;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final standfirst = this.standfirst;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: AppTypography.display.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        if (standfirst != null) ...[
          SizedBox(height: ext.gapY),
          Text(
            standfirst,
            style: AppTypography.bodyLg.copyWith(color: ext.ink2),
          ),
        ],
      ],
    );
  }
}
