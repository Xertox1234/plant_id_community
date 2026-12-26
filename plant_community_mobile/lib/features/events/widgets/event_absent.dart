import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../forum/widgets/forum_style.dart';

/// The page of an event that is gone.
class EventGone extends StatelessWidget {
  const EventGone({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Event')),
    body: SafeArea(
      child: SingleChildScrollView(
        child: Center(
          child: Column(
            children: [
              // It can take the place of an event being read.
              Semantics(
                container: true,
                liveRegion: true,
                child: const ForumEmptyState(
                  icon: LucideIcons.calendarX2,
                  title: 'Event not found',
                  body: 'It may have been removed, or the link may be wrong.',
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: ClayButton(
                  label: 'See all events',
                  variant: ClayButtonVariant.outline,
                  size: ClayButtonSize.medium,
                  wrap: true,
                  onPressed: () => context.go(AppRoutes.events),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The page while its event loads.
class EventSkeleton extends StatelessWidget {
  const EventSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final fill = context.canopy.surface3;
    Widget block(double? width, double height, double radius) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
    return Semantics(
      container: true,
      label: 'Loading event',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          block(double.infinity, 193, AppSpacing.rLg),
          const SizedBox(height: 18),
          block(260, 30, AppSpacing.rXs),
          const SizedBox(height: 12),
          block(190, 14, AppSpacing.rXs),
          const SizedBox(height: 24),
          for (var i = 0; i < 2; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                children: [
                  block(48, 48, AppSpacing.rSm),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      block(170, 16, AppSpacing.rXs),
                      block(120, 14, AppSpacing.rXs),
                    ],
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          block(double.infinity, 128, AppSpacing.rMd),
        ],
      ),
    );
  }
}
