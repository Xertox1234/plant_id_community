/// Where an event's forum thread is: the way to it, to start one, or why it is
/// not up. Ported from web/src/components/events/EventDiscussion.tsx and
/// StartThreadDialog.tsx.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../forum/providers/forum_providers.dart'
    show categoriesProvider, forumViewerProvider;
import '../models/event.dart';
import '../providers/events_providers.dart';
import '../providers/host_actions.dart';
import '../providers/host_news.dart';
import '../providers/postable_forums.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import '../utils/event_form.dart' show noForum;
import 'event_parts.dart';
import 'event_sheets.dart';
import 'form_fields.dart';
import 'forum_field.dart';
import 'host_sheets.dart' show closeSheet;

/// Nothing while there is nothing to show; otherwise with the gap below it.
/// Everyone sees an open thread, and only the host the rest.
class ThreadRow extends ConsumerStatefulWidget {
  const ThreadRow({
    super.key,
    required this.event,
    required this.actions,
    required this.isHost,
  });

  final EventDetail event;

  /// The page's own.
  final HostActionsProvider actions;

  /// Not staff looking after someone else's event.
  final bool isHost;

  @override
  ConsumerState<ThreadRow> createState() => _ThreadRowState();
}

class _ThreadRowState extends ConsumerState<ThreadRow> {
  /// Said until the page closes or there is a thread, and not again when it is
  /// next opened.
  ThreadFailure? _failure;

  Future<void> _start() async {
    final actions = ref.read(widget.actions.notifier)..clear();
    final isDone = await showEventSheet<bool>(
      context,
      builder: (_) =>
          _ThreadSheet(actions: actions, forum: _failure?.forum ?? ''),
    );
    if (isDone != true) return;
    // Once the page shows what became of it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _announce();
    });
  }

  /// Says that there is a thread now, as its row does. What the page says of it
  /// instead, that announces.
  void _announce() {
    if (ref.read(widget.actions) != null) return;
    if (widget.event.discussion?.state == DiscussionState.available) return;
    if (_row() case RowBox(:final title)) {
      SemanticsService.sendAnnouncement(
        View.of(context),
        title,
        Directionality.of(context),
      );
    }
  }

  /// Takes in the [failure] told once.
  void _hear(ThreadFailure? failure) {
    if (failure == null) return;
    _failure = failure;
    // Not now: the tree is being built.
    final pending = ref.read(pendingThreadFailuresProvider.notifier);
    final slug = widget.event.slug;
    scheduleMicrotask(() => pending.take(slug));
  }

  @override
  Widget build(BuildContext context) {
    final discussion = widget.event.discussion;
    if (widget.isHost) {
      _hear(
        ref.watch(
          pendingThreadFailuresProvider.select(
            (failures) => failures[widget.event.slug],
          ),
        ),
      );
    }
    if (discussion?.state != DiscussionState.available) _failure = null;
    final row = _row();
    return row == null
        ? const SizedBox.shrink()
        : Padding(padding: const EdgeInsets.only(bottom: 14), child: row);
  }

  Widget? _row() => switch (widget.event.discussion) {
    final EventDiscussion one when one.state == DiscussionState.open => _open(
      one,
    ),
    final EventDiscussion one when widget.isHost => _own(one.state),
    _ => null,
  };

  Widget? _open(EventDiscussion thread) {
    final id = thread.topicId;
    if (id == null) return null;
    final replies = thread.replies ?? 0;
    final count = NumberFormat.decimalPattern('en_US').format(replies);
    return RowBox(
      icon: LucideIcons.messagesSquare,
      title: 'Talk about it in the forum',
      subtitle: [
        ?thread.place,
        '$count ${replies == 1 ? 'reply' : 'replies'}',
      ].join(', '),
      trail: LucideIcons.chevronRight,
      onTap: () =>
          context.pushNamed('forumTopic', pathParameters: {'id': '$id'}),
    );
  }

  Widget? _own(DiscussionState state) => switch (state) {
    DiscussionState.open => null,
    DiscussionState.pending => const RowBox(
      icon: LucideIcons.clock,
      title: 'Thread awaiting approval',
      subtitle:
          'A moderator checks it first. Only you see this. Your event is live.',
    ),
    DiscussionState.hidden => const RowBox(
      icon: LucideIcons.messagesSquare,
      title: 'Thread hidden by a moderator',
      subtitle: 'Only you see this. Your event is still live.',
    ),
    DiscussionState.available => switch (_failure) {
      final failure? => Trouble(
        icon: null,
        title: 'The forum thread wasn’t created',
        lines: [threadFailureText(failure.code)],
        action: 'Try again',
        onAction: _start,
      ),
      null => RowBox(
        icon: LucideIcons.messagesSquare,
        title: 'Create a forum thread',
        subtitle: 'Give people a place to ask questions',
        trail: LucideIcons.plus,
        onTap: _start,
      ),
    },
  };
}

/// Asks for the forum, and starts the thread there. It pops true once there is
/// nothing left to ask.
class _ThreadSheet extends ConsumerStatefulWidget {
  const _ThreadSheet({required this.actions, required this.forum});

  final HostActions actions;

  /// The slug of the forum picked to begin with, if any.
  final String forum;

  @override
  ConsumerState<_ThreadSheet> createState() => _ThreadSheetState();
}

class _ThreadSheetState extends ConsumerState<_ThreadSheet> {
  static const _field = 'forum';

  final _anchors = FormAnchors();
  late String _forum = widget.forum;
  String? _wrong;
  String? _failure;
  bool _isSending = false;

  @override
  void dispose() {
    _anchors.dispose();
    super.dispose();
  }

  void _refuseForum(String text) {
    setState(() => _wrong = text);
    SemanticsService.sendAnnouncement(
      View.of(context),
      text,
      Directionality.of(context),
      assertiveness: Assertiveness.assertive,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _anchors.goTo(_field);
    });
  }

  Future<void> _create() async {
    if (_isSending) return;
    setState(() => _failure = _wrong = null);
    if (_forum.isEmpty) return _refuseForum(noForum);
    setState(() => _isSending = true);
    final trouble = await widget.actions.startThread(_forum);
    if (!mounted) return;
    if (trouble == null) return closeSheet(context, true);
    setState(() => _isSending = false);
    if (trouble.isForum) {
      // It has closed since: it is not to be offered again.
      ref.invalidate(categoriesProvider(widget.actions.viewer));
      return _refuseForum(trouble.text);
    }
    setState(() => _failure = trouble.text);
  }

  @override
  Widget build(BuildContext context) {
    final HostActions(:slug, :viewer) = widget.actions;
    ref
      // It was opened by someone else.
      ..listen(forumViewerProvider, (_, _) => closeSheet<void>(context))
      ..listen(eventDetailProvider(slug, viewer), (_, now) {
        final error = now.error;
        if (error is EventFailure && error.kind == FailureKind.gone) {
          closeSheet<void>(context);
        }
      });
    final forums = ref.watch(postableForumsProvider(viewer)).value;
    final hasNone = forums != null && forums.isEmpty;
    return EventSheet(
      title: 'Create a forum thread',
      confirm: _isSending ? 'Creating…' : 'Create thread',
      back: 'Back',
      busy: _isSending,
      error: _failure,
      onConfirm: hasNone ? null : _create,
      children: [
        const SizedBox(height: 8),
        Text(
          'It opens with your event’s name and description, and shows the '
          'event with its reply buttons.',
          style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
        ),
        const SizedBox(height: 22),
        ForumField(
          viewer: viewer,
          value: _forum,
          error: _wrong,
          focusNode: _anchors.nodeOf(_field),
          onChanged: _isSending
              ? null
              : (forum) => setState(() {
                  _forum = forum;
                  _wrong = null;
                }),
        ),
      ],
    );
  }
}
