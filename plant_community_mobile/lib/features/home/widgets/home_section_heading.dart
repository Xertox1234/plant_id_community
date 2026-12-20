import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';

/// A section's heading on Home, with an optional link at the row's end.
class HomeSectionHeading extends StatelessWidget {
  const HomeSectionHeading(this.title, {super.key, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final trailing = this.trailing;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: AppTypography.h3.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}
