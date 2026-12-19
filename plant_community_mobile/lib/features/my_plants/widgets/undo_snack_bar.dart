import 'dart:async';

import 'package:flutter/material.dart';

import '../my_plants_constants.dart';

/// What Undo says when the change was already written.
const String alreadySavedMessage = 'Already saved';

/// Shows "[message] · Undo" for a change held in the outbox's undo window,
/// replacing any snackbar on screen, and takes it down when the window
/// ends: after that the change is written and Undo could do nothing.
///
/// [onUndo] returns whether the change was still held and is now dropped
/// (`MyPlantsOutbox.undo`). When it was already written (the app went
/// inactive, which commits what is held, while this was up), the tap says
/// [alreadySavedMessage] instead, so Undo never seems to work when it did
/// not.
///
/// Call it right after `outbox.send(..., undoWindow: window)`, so the two
/// windows start together. `persist: false` because the SDK otherwise keeps
/// a snackbar with an action up until it is tapped (docs/rules/flutter.md).
void showUndoSnackBar(
  BuildContext context, {
  required String message,
  required bool Function() onUndo,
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
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () {
          if (onUndo()) return;
          // Only enqueue: the action hides this snack bar itself right
          // after, which brings the notice up. Hiding it here first would
          // let that hide take the notice down instead.
          messenger.showSnackBar(
            const SnackBar(content: Text(alreadySavedMessage)),
          );
        },
      ),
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
