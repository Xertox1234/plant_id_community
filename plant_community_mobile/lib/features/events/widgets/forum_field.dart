/// Where an event's thread is to be started: the input for it, and that part of
/// a new event's form. Ported from web/src/components/events/ForumField.tsx.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../forum/providers/forum_providers.dart' show categoriesProvider;
import '../../forum/widgets/forum_style.dart';
import '../providers/event_forms.dart';
import '../providers/postable_forums.dart';
import '../utils/load_failure.dart';
import 'form_fields.dart';
import 'form_schedule.dart' show pickFrom;

/// The forum picked, by its slug.
class ForumField extends ConsumerStatefulWidget {
  const ForumField({
    super.key,
    required this.viewer,
    required this.value,
    required this.onChanged,
    required this.focusNode,
    this.help,
    this.error,
  });

  final String? viewer;

  /// Empty until one is picked.
  final String value;

  /// Null while it cannot be changed.
  final ValueChanged<String>? onChanged;
  final FocusNode focusNode;
  final String? help;
  final String? error;

  @override
  ConsumerState<ForumField> createState() => _ForumFieldState();
}

class _ForumFieldState extends ConsumerState<ForumField> {
  /// The trace of the failure "Try again" was pressed on (see [hasFailed]).
  StackTrace? _asked;

  /// What the forum picked was last listed as: one refused can be listed no
  /// more, and is still shown.
  PostableForum? _last;

  Future<void> _pick(List<PostableForum> forums) async {
    final picked = await pickFrom<String>(
      context,
      title: 'Forum',
      selected: widget.value,
      groups: [
        (null, [for (final forum in forums) (forum.slug, forum.label)]),
      ],
    );
    if (picked != null && mounted) widget.onChanged?.call(picked);
  }

  void _askAgain(StackTrace? failure) {
    setState(() => _asked = failure);
    unawaited(ref.read(categoriesProvider(widget.viewer).notifier).refresh());
  }

  @override
  Widget build(BuildContext context) {
    final ForumField(:viewer, :value, :onChanged, :error) = widget;
    final loaded = ref.watch(postableForumsProvider(viewer));
    final forums = loaded.value;
    final failed = hasFailed(loaded, asked: _asked);
    final listed = forums?.where((forum) => forum.slug == value).firstOrNull;
    if (listed != null) _last = listed;
    final name = _last?.slug == value ? _last?.label : null;
    // One just refused stays: its message would go with it.
    if (forums != null &&
        value.isNotEmpty &&
        listed == null &&
        error == null &&
        onChanged != null) {
      // It has closed since. Not now: the tree is being built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onChanged?.call('');
      });
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FormPick(
          label: 'Forum',
          value: value.isEmpty ? '' : name ?? 'The forum you picked',
          hint: forums == null && !failed ? 'Loading…' : 'Pick a forum',
          help: widget.help,
          error: error,
          focusNode: widget.focusNode,
          onTap: forums == null || forums.isEmpty || onChanged == null
              ? null
              : () => _pick(forums),
        ),
        if (forums != null && forums.isEmpty)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: 6, left: 16, right: 16),
              child: Text(
                'There’s no forum you can post in.',
                style: AppTypography.bodySm.copyWith(
                  color: context.canopy.ink2,
                ),
              ),
            ),
          ),
        if (failed) ...[
          Semantics(
            liveRegion: true,
            child: const FormError('The forums didn’t load.', indent: 16),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: ClayButton(
              label: 'Try again',
              variant: ClayButtonVariant.outline,
              size: ClayButtonSize.medium,
              onPressed: () => _askAgain(loaded.stackTrace),
            ),
          ),
        ],
      ],
    );
  }
}

/// The form's "Forum": whether to start a thread, and where. Nothing for a host
/// who can post in no forum.
class FormForum extends ConsumerWidget {
  const FormForum({super.key, required this.model, required this.anchors});

  final EventFormModel model;
  final FormAnchors anchors;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final form = model.form;
    final forums = ref.watch(postableForumsProvider(model.viewer)).value;
    // Once it is on it stays, to be turned off again.
    if (forums != null && forums.isEmpty && !form.thread) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 14),
        const ForumSectionHeader('Forum'),
        FormSwitch(
          label: 'Create forum thread',
          help:
              'A place to talk about the event. It shows the event with its '
              'reply buttons.',
          value: form.thread,
          onChanged: model.isSending ? null : model.setThread,
        ),
        if (form.thread) ...[
          const SizedBox(height: 14),
          ForumField(
            viewer: model.viewer,
            value: form.forum,
            help: 'The thread opens with your event’s name and description.',
            error: model.errors['forum'],
            focusNode: anchors.nodeOf('forum'),
            onChanged: model.isSending
                ? null
                : (forum) =>
                      model.change('forum', model.form.copyWith(forum: forum)),
          ),
        ],
      ],
    );
  }
}
