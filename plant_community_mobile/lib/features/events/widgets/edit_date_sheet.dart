/// One date of a repeating event: its times and the host's note for the day.
/// Only the note where its times cannot change. Ported from
/// web/src/components/events/EditDateDialog.tsx.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../models/event.dart';
import '../providers/host_actions.dart';
import '../services/events_api.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart';
import '../utils/event_zones.dart';
import '../utils/events_clock.dart';
import '../utils/viewer_zone.dart';
import 'event_parts.dart';
import 'event_sheets.dart';
import 'form_fields.dart';
import 'host_sheets.dart' show closeSheet;

/// Opens the sheet and waits for it to close. The page says what was saved.
Future<void> showEditDateSheet(
  BuildContext context,
  HostActions actions, {
  required EventDetail event,
  required EventDateRow row,
}) async {
  await showEventSheet<void>(
    context,
    builder: (_) => _EditDateSheet(event: event, row: row, actions: actions),
  );
  await actions.leaveDate(row.uuid);
}

const _start = 'start_time';
const _end = 'end_time';
const _note = 'note';

/// Refusals that are about the date, not about the time put in.
const _noTimes = {
  'already_started',
  'date_cancelled',
  'all_day_event',
  'date_over',
};

class _EditDateSheet extends ConsumerStatefulWidget {
  const _EditDateSheet({
    required this.event,
    required this.row,
    required this.actions,
  });

  /// Both as they were when it opened: the page behind can load again.
  final EventDetail event;
  final EventDateRow row;
  final HostActions actions;

  @override
  ConsumerState<_EditDateSheet> createState() => _EditDateSheetState();
}

class _EditDateSheetState extends ConsumerState<_EditDateSheet> {
  final _anchors = FormAnchors();

  /// By the clock of the event's zone, as the API has them.
  late final Map<String, String> _saved = {
    _start: clockOf(widget.row.localStart),
    _end: clockOf(widget.row.localEnd),
    _note: widget.row.note,
  };
  late final Map<String, String> _values = {
    ..._saved,
    ...widget.actions.unansweredOf(widget.row.uuid).cast(),
  };
  late bool _hasTimes =
      !widget.event.allDay &&
      widget.event.status == EventStatus.live &&
      !widget.row.cancelled &&
      widget.row.startsAt.isAfter(ref.read(eventsClockProvider)());

  ({String name, String text})? _wrong;
  String? _failure;
  bool _isSending = false;

  @override
  void dispose() {
    _anchors.dispose();
    super.dispose();
  }

  bool _isNew(String name) => _values[name] != _saved[name];

  bool get _isPastMidnight => _values[_end]!.compareTo(_values[_start]!) <= 0;

  /// The server's rule: an end at or before the start is on the next day, but
  /// not if only one of the two was changed and the date did not go past
  /// midnight.
  bool get _mayPassMidnight =>
      _isNew(_start) && _isNew(_end) ||
      _saved[_end]!.compareTo(_saved[_start]!) <= 0;

  void _change(String name, String value) => setState(() {
    _values[name] = value;
    final wrong = _wrong?.name;
    if (wrong == name || wrong != _note && name != _note) _wrong = null;
  });

  void _refuse(String name, String text) {
    setState(() => _wrong = (name: name, text: text));
    SemanticsService.sendAnnouncement(
      View.of(context),
      text,
      Directionality.of(context),
      assertiveness: Assertiveness.assertive,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _anchors.goTo(name);
    });
  }

  Future<void> _save() async {
    if (_isSending) return;
    setState(() {
      _failure = null;
      _wrong = null;
    });
    if (_hasTimes && _isPastMidnight && !_mayPassMidnight) {
      return _refuse(
        _isNew(_start) ? _start : _end,
        _values[_end] == _values[_start]
            ? 'The end must be after the start.'
            : 'The end is before the start.',
      );
    }
    final uuid = widget.row.uuid;
    final again = widget.actions.unansweredOf(uuid);
    final note = _values[_note]!.trim();
    final body = {
      if (_hasTimes)
        for (final name in [_start, _end])
          if (_isNew(name) || again.containsKey(name)) name: _values[name],
      if (note != _saved[_note] || again.containsKey(_note)) _note: note,
    };
    if (body.isEmpty) return closeSheet<void>(context);

    setState(() => _isSending = true);
    try {
      await widget.actions.saveDate(widget.row, body);
      if (mounted) closeSheet<void>(context);
    } catch (error) {
      if (!mounted) return;
      setState(() => _isSending = false);
      final (code, fields) = error is EventFailure
          ? (error.code, error.fields)
          : (null, const <String, String>{});
      final isAboutDate = _noTimes.contains(code);
      final name = fields.keys.where(_saved.containsKey).firstOrNull;
      if (name != null && !isAboutDate) return _refuse(name, fields[name]!);
      setState(() {
        if (isAboutDate) _hasTimes = false;
        _failure = saveErrorText(error);
      });
    }
  }

  Future<void> _pickTime(String name) async {
    final [hour, minute, ...] = _values[name]!
        .split(':')
        .map(int.parse)
        .toList();
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: hour, minute: minute),
      helpText: name == _start ? 'Start time' : 'End time',
      // For typing it is wider than a small phone, and its OK is cut off.
      initialEntryMode: MediaQuery.sizeOf(context).width < 360
          ? TimePickerEntryMode.dialOnly
          : TimePickerEntryMode.dial,
    );
    if (picked == null || !mounted) return;
    String two(int n) => '$n'.padLeft(2, '0');
    _change(name, '${two(picked.hour)}:${two(picked.minute)}');
  }

  /// The phone's own back closes the sheet as its button does; an outside tap
  /// may be a slip.
  Future<bool> _onSystemBack() async {
    final isOnTop = ModalRoute.of(context)?.isCurrent ?? false;
    if (!isOnTop) return false;
    if (!_isSending) closeSheet<void>(context);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // It was opened by someone else.
    ref.listen(forumViewerProvider, (_, _) => closeSheet<void>(context));
    final _EditDateSheet(:event, :row) = widget;
    final now = ref.watch(eventsClockProvider)();
    final wrong = _wrong;
    return BackButtonListener(
      onBackButtonPressed: _onSystemBack,
      child: EventSheet(
        title: 'Edit ${dayName(row.localDate, DayStyle.short, now: now)}',
        confirm: _isSending ? 'Saving…' : 'Save',
        back: 'Back',
        busy: _isSending,
        held: _saved.keys.any(_isNew),
        error: _failure,
        onConfirm: _save,
        onBack: () => closeSheet<void>(context),
        children: [
          const SizedBox(height: 22),
          if (_hasTimes) ...[
            ..._times(event, row, now: now),
            const SizedBox(height: 18),
          ],
          FormWords(
            label: 'Note for this date',
            help:
                'Shows on the list and the event page, for example “Indoors '
                'today”.',
            value: _values[_note]!,
            max: 140,
            enabled: !_isSending,
            error: wrong?.name == _note ? wrong?.text : null,
            focusNode: _anchors.nodeOf(_note),
            onChanged: (text) => _change(_note, text),
          ),
          if (_hasTimes) ...[
            const SizedBox(height: 10),
            Text(
              'If you change the time, anyone attending this date is told.',
              style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _times(
    EventDetail event,
    EventDateRow row, {
    required DateTime now,
  }) {
    final wrong = _wrong;
    Widget time(String name, String label, String spoken) => FormPick(
      label: label,
      name: spoken,
      value: clockText(_values[name]!),
      icon: LucideIcons.clock,
      problem: wrong?.name == name ? wrong?.text : null,
      focusNode: _anchors.nodeOf(name),
      onTap: _isSending ? null : () => _pickTime(name),
    );
    final nextDay = dayName(
      addDays(row.localDate, 1),
      DayStyle.short,
      now: now,
    );
    final isElsewhere = zoneNote(
      event,
      row,
      viewerZone: ref.watch(viewerZoneProvider).value,
    ).isNotEmpty;
    return [
      Pair(
        need: 260,
        gapWidth: 10,
        gapHeight: 18,
        first: time(_start, 'Starts', 'Start time'),
        second: time(_end, 'Ends', 'End time'),
      ),
      if (wrong != null && wrong.name != _note)
        // The input tells a screen reader.
        ExcludeSemantics(child: FormError(wrong.text, indent: 20)),
      for (final text in [
        if (_isPastMidnight && _mayPassMidnight) 'Ends on $nextDay.',
        if (isElsewhere) 'Times are ${zoneLabel(event.timezone)}.',
      ])
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            text,
            style: AppTypography.body.copyWith(color: context.canopy.ink2),
          ),
        ),
    ];
  }
}
