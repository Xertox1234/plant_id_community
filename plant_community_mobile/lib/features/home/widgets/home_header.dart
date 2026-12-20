import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../shared/widgets/brand_mark.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../services/auth_service.dart';
import '../../my_plants/data/pending_actions.dart';
import '../home_providers.dart';

/// Home's top row: today's date, and the way to the profile (or to sign in).
///
/// It keeps its own clock so the date turns over at midnight and on resume
/// for a signed-out visitor too, who has no My Plants view to rebuild it.
class HomeHeader extends ConsumerStatefulWidget {
  const HomeHeader({super.key, this.now});

  /// The clock; `myPlantsClockProvider` when null.
  final DateTime Function()? now;

  static const avatarKey = Key('home-avatar');

  @override
  ConsumerState<HomeHeader> createState() => _HomeHeaderState();
}

class _HomeHeaderState extends ConsumerState<HomeHeader> {
  Timer? _midnight;
  late final AppLifecycleListener _lifecycle;

  DateTime _now() {
    final DateTime Function() clock =
        widget.now ?? ref.read(myPlantsClockProvider);
    return clock();
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _scheduleMidnight();
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {});
    _scheduleMidnight();
  }

  void _scheduleMidnight() {
    _midnight?.cancel();
    final now = _now().toLocal();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(
      next.difference(now) + const Duration(seconds: 1),
      _refresh,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final signedIn = ref.watch(currentUserIdProvider) != null;
    final date = DateFormat('EEE d MMM').format(_now().toLocal()).toUpperCase();
    // The brand and the account on one line; the date sits under them,
    // directly over the headline it dates ("Sat 19 Dec / Nothing to do
    // today.").
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            // A hairline keeps the dark tile's edge on the dark page.
            ExcludeSemantics(
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(30 * 18 / 64),
                  border: Border.all(color: ext.line2),
                ),
                child: const BrandMark(size: 30),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Houseplant MD',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.h3.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
            if (signedIn)
              _Avatar(name: ref.watch(homeDisplayNameProvider))
            else
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: () => context.push(AppRoutes.login),
                child: const Text('Sign in'),
              ),
          ],
        ),
        SizedBox(height: ext.gapY),
        Text(
          date,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.label.copyWith(color: ext.ink2),
        ),
      ],
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.name});

  final String? name;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final name = this.name;
    return Semantics(
      button: true,
      label: 'Profile',
      excludeSemantics: true,
      // excludeSemantics drops the InkResponse's own tap action.
      onTap: () => context.go(AppRoutes.profile),
      child: InkResponse(
        key: HomeHeader.avatarKey,
        radius: 24,
        onTap: () => context.go(AppRoutes.profile),
        child: SizedBox.square(
          dimension: 44,
          child: Center(
            child: Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: ext.surface3,
                shape: BoxShape.circle,
                border: Border.all(color: ext.line),
              ),
              child: name == null
                  ? Icon(LucideIcons.user, size: 18, color: ext.ink2)
                  : Text(
                      name.characters.first.toUpperCase(),
                      textScaler: TextScaler.noScaling,
                      style: AppTypography.uiLabel.copyWith(
                        color: cs.onSurface,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
