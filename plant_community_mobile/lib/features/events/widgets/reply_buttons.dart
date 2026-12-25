import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../models/event.dart';
import 'event_parts.dart';

/// Attending and Not attending. Each press says which was pressed, the chosen
/// one too: what that means is the caller's.
class ReplyButtons extends StatelessWidget {
  const ReplyButtons({
    super.key,
    required this.reply,
    required this.onReply,
    this.busy = false,
  });

  /// The viewer's own reply.
  final Reply? reply;
  final ValueChanged<Reply>? onReply;

  /// A reply is on its way: no presses until it lands.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final send = busy ? null : onReply;
    final buttons = Pair(
      need: 250,
      first: _ReplyButton(value: Reply.attending, reply: reply, onReply: send),
      second: _ReplyButton(
        value: Reply.notAttending,
        reply: reply,
        onReply: send,
      ),
    );
    // The app's look for a control that takes no presses.
    return Opacity(opacity: send == null ? 0.5 : 1, child: buttons);
  }
}

class _ReplyButton extends StatelessWidget {
  const _ReplyButton({
    required this.value,
    required this.reply,
    required this.onReply,
  });

  final Reply value;
  final Reply? reply;
  final ValueChanged<Reply>? onReply;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    final yes = value == Reply.attending;
    final on = reply == value;
    // Before any reply, Attending is the call to action.
    final main = yes && reply == null;
    final ink = main ? colors.onPrimary : colors.onSurface;
    final label = yes ? 'Attending' : 'Not attending';
    final accent = yes ? canopy.statusOk : canopy.ink2;
    final radius = BorderRadius.circular(AppSpacing.rPill);
    final send = onReply;
    final press = send == null ? null : () => send(value);
    return Semantics(
      container: true,
      button: true,
      enabled: press != null,
      selected: on,
      label: label,
      onTap: press,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: main ? canopy.ctaGradient : null,
          color: on
              ? (yes
                    ? canopy.statusOk.withValues(alpha: 0.16)
                    : canopy.surface3)
              : null,
          border: main
              ? null
              : Border.all(
                  color: on ? accent : canopy.ink3.withValues(alpha: 0.6),
                  width: on ? 1.5 : 1,
                ),
          borderRadius: radius,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: press,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (on) ...[
                    Icon(
                      yes ? LucideIcons.check : LucideIcons.x,
                      size: 18,
                      color: yes ? canopy.statusOk : ink,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: AppTypography.button.copyWith(color: ink),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
