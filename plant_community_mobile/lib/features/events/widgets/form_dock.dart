import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_notice.dart';
import '../../../shared/widgets/clay_button.dart';
import '../providers/event_forms.dart';
import '../utils/form_text.dart';
import 'event_sheets.dart';

/// The button that sends the form, and why it could not be sent.
class FormDock extends StatelessWidget {
  const FormDock({
    super.key,
    required this.model,
    required this.isSignedOut,
    required this.onSend,
    required this.onSignIn,
  });

  final EventFormModel model;
  final bool isSignedOut;
  final VoidCallback onSend;
  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final isEdit = model.isEdit;
    final trouble = isSignedOut
        ? 'Your session has ended. Sign in again.'
        : model.failure;
    final height = MediaQuery.sizeOf(context).height;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: canopy.ground,
        border: Border(top: BorderSide(color: canopy.line)),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (trouble != null) ...[
                // Large text on a small phone: the form keeps its half.
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: height * 0.35),
                  child: SingleChildScrollView(
                    child: CanopyNotice(
                      tone: CanopyNoticeTone.error,
                      message: trouble,
                      // A failure is announced as it comes.
                      liveRegion: isSignedOut,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: ClayButton(
                  label: isSignedOut
                      ? 'Sign in'
                      : isEdit
                      ? 'Save changes'
                      : 'Publish event',
                  size: ClayButtonSize.medium,
                  fullWidth: true,
                  wrap: true,
                  loading: model.isSending || model.sent != null,
                  loadingLabel: isEdit ? 'Saving…' : 'Publishing…',
                  onPressed: isSignedOut
                      ? onSignIn
                      : model.isPicking
                      ? null
                      : onSend,
                ),
              ),
              if (!isEdit && trouble == null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'It goes live right away. You can edit or cancel it later.',
                    textAlign: TextAlign.center,
                    style: AppTypography.bodySm.copyWith(color: canopy.ink2),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks before what was filled in is lost. It closes by itself once there is
/// nothing left to ask: the form was sent, or it is another account's phone now.
class LeaveFormSheet extends StatefulWidget {
  const LeaveFormSheet({super.key, required this.model});

  final EventFormModel model;

  @override
  State<LeaveFormSheet> createState() => _LeaveFormSheetState();
}

class _LeaveFormSheetState extends State<LeaveFormSheet> {
  @override
  void initState() {
    super.initState();
    widget.model.addListener(_onModel);
  }

  @override
  void dispose() {
    widget.model.removeListener(_onModel);
    super.dispose();
  }

  void _onModel() {
    final model = widget.model;
    if (model.sent == null && !model.isClosed) return setState(() {});
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final (:title, :message) = leaveText(
      isEdit: model.isEdit,
      isSending: model.isSending,
      isUnsure: model.isUnsure,
    );
    return EventSheet(
      title: title,
      confirm: 'Leave',
      back: 'Keep editing',
      danger: true,
      onConfirm: () => Navigator.of(context).pop(true),
      children: [
        const SizedBox(height: 8),
        Text(
          message,
          style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
        ),
      ],
    );
  }
}
