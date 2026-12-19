import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/my_plants_outbox.dart';
import '../data/my_plants_view.dart';

/// Shows each of the server's rejections of a My Plants change once, as a
/// SnackBar, then dismisses it. For every My Plants screen; call
/// [listenForRejections] from `initState`.
///
/// The tab stays mounted under a plant page, so two screens hear the same
/// notice: the one whose post-frame callback runs first shows and dismisses
/// it, and the other finds it already gone.
mixin RejectionSnackBars<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  final _seenRejections = <String>{};

  void listenForRejections() {
    ref.listenManual(
      myPlantsViewProvider.select((v) => v.rejections),
      (_, next) => _show([
        for (final n in next)
          if (_seenRejections.add(n.actionId)) n.actionId,
      ]),
      fireImmediately: true,
    );
  }

  void _show(List<String> ids) {
    if (ids.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      final outbox = ref.read(myPlantsOutboxProvider);
      final live = ref.read(myPlantsViewProvider).rejections;
      for (final n in live) {
        if (!ids.contains(n.actionId)) continue;
        messenger?.showSnackBar(SnackBar(content: Text(n.message)));
        outbox.dismissRejection(n.actionId);
      }
    });
  }
}
