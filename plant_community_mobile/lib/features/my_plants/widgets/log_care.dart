import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/my_plants_outbox.dart';
import '../data/my_plants_view.dart';
import '../data/pending_actions.dart';
import '../my_plants_constants.dart';
import 'undo_snack_bar.dart';

/// "Watered" / "Fed" / the Care list's check box: queues `log_care` with the
/// undo window (the overlay shows it at once), gives a short buzz, and
/// offers "Watered Pothos · Undo". [onUndo] runs only when the outbox undo
/// dropped the log; too late, the snack bar says it is already saved.
/// Returns the outbox action id of the log.
String logDueCare(
  BuildContext context,
  WidgetRef ref,
  DueCare due, {
  VoidCallback? onUndo,
}) {
  final outbox = ref.read(myPlantsOutboxProvider);
  final id = outbox.send(
    LogCare(plant: due.plant.uuid, activity: due.task.taskType),
    undoWindow: myPlantsUndoWindow,
  );
  unawaited(HapticFeedback.lightImpact());
  final verb = due.task.taskType == 'watering' ? 'Watered' : 'Fed';
  final name = due.plant.commonName.trim().isEmpty
      ? due.plant.scientificName
      : due.plant.commonName;
  showUndoSnackBar(
    context,
    message: '$verb $name',
    onUndo: () {
      if (!outbox.undo(id)) return false;
      onUndo?.call();
      return true;
    },
  );
  return id;
}
