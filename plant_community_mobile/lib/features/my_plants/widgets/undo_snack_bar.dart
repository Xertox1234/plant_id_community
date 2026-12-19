import 'dart:async';

import 'package:flutter/material.dart';

import '../my_plants_constants.dart';

/// Shows "[message] · Undo" for a change held in the outbox's undo window,
/// replacing any snackbar on screen, and takes it down when the window
/// ends: after that the change is written and Undo could do nothing.
///
/// Call it right after `outbox.send(..., undoWindow: window)`, so the two
/// windows start together. `persist: false` because the SDK otherwise keeps
/// a snackbar with an action up until it is tapped (docs/rules/flutter.md).
void showUndoSnackBar(
  BuildContext context, {
  required String message,
  required VoidCallback onUndo,
  Duration window = myPlantsUndoWindow,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.hideCurrentSnackBar();
  var closed = false;
  final controller = messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      duration: window,
      persist: false,
      action: SnackBarAction(label: 'Undo', onPressed: onUndo),
    ),
  );
  final timer = Timer(window, () {
    if (!closed) messenger.hideCurrentSnackBar();
  });
  unawaited(
    controller.closed.then((_) {
      closed = true;
      timer.cancel();
    }),
  );
}
