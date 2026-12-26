import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../forum/widgets/forum_style.dart';
import '../providers/event_forms.dart';
import '../utils/event_dates.dart';
import '../utils/event_form.dart';
import '../utils/event_zones.dart';
import '../utils/events_clock.dart';
import '../utils/form_text.dart';
import '../utils/viewer_zone.dart';
import 'event_parts.dart';
import 'event_sheets.dart';
import 'form_fields.dart';

/// How far ahead the server lets an event start.
const _yearsAhead = 5;

/// The event form's "When": the first date, and how it repeats.
///
/// Days and times stay text by the clock of the event's zone. A picker's
/// [DateTime] is only ever read for the day it names.
class FormSchedule extends ConsumerWidget {
  const FormSchedule({super.key, required this.model, required this.anchors});

  final EventFormModel model;
  final FormAnchors anchors;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final form = model.form;
    final errors = model.errors;
    final lock = model.lock;
    final isOpen = lock == null && !model.isSending;
    final canopy = context.canopy;

    Widget moment({
      required String label,
      required String day,
      required String time,
      required bool isStart,
    }) {
      final part = isStart ? 'start' : 'end';
      final dateProblem = errors['${part}_date'];
      final timeProblem = form.allDay ? null : errors['${part}_time'];
      final date = FormPick(
        label: label,
        value: _dayText(day),
        icon: LucideIcons.calendar,
        problem: dateProblem ?? timeProblem,
        focusNode: anchors.nodeOf('${part}_date'),
        onTap: isOpen ? () => _pickDate(context, ref, isStart: isStart) : null,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (form.allDay)
            date
          else
            Pair(
              need: 320,
              firstFlex: 3,
              secondFlex: 2,
              gapWidth: 10,
              gapHeight: 18,
              first: date,
              second: FormPick(
                label: 'Time',
                name: isStart ? 'Start time' : 'End time',
                value: clockText(time),
                icon: null,
                problem: timeProblem,
                focusNode: anchors.nodeOf('${part}_time'),
                onTap: isOpen
                    ? () => _pickTime(context, isStart: isStart)
                    : null,
              ),
            ),
          for (final problem in {?dateProblem, ?timeProblem})
            ExcludeSemantics(child: FormError(problem, indent: 20)),
        ],
      );
    }

    final preview = repeatPreview(form);
    final dayError = errors['repeat.weekdays'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ForumSectionHeader('When'),
        if (lock != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              lockText(lock),
              style: AppTypography.body.copyWith(color: canopy.ink2),
            ),
          ),
        FormSwitch(
          label: 'All day',
          help: 'For sales and events without set hours',
          value: form.allDay,
          error: errors['all_day'],
          focusNode: anchors.nodeOf('all_day'),
          onChanged: isOpen
              ? (on) => model.change('all_day', form.copyWith(allDay: on))
              : null,
        ),
        const SizedBox(height: 14),
        moment(
          label: form.repeats ? 'First date' : 'Starts',
          day: form.startDate,
          time: form.startTime,
          isStart: true,
        ),
        const SizedBox(height: 18),
        moment(
          label: 'Ends',
          day: form.endDate,
          time: form.endTime,
          isStart: false,
        ),
        const SizedBox(height: 18),
        FormPick(
          label: 'Time zone',
          value: form.timezone.isEmpty ? '' : zoneLabel(form.timezone),
          hint: 'Pick a time zone',
          error: errors['timezone'],
          focusNode: anchors.nodeOf('timezone'),
          onTap: isOpen
              ? () => _pickZone(context, ref.read(viewerZoneProvider).value)
              : null,
        ),
        const SizedBox(height: 8),
        FormSwitch(
          label: 'Repeats',
          help: 'For weekly markets and regular events',
          value: form.repeats,
          focusNode: anchors.nodeOf('repeat'),
          onChanged: isOpen ? (on) => _setRepeats(context, on) : null,
        ),
        if (form.repeats) ...[
          const SizedBox(height: 14),
          FormPick(
            label: 'How often',
            value: _often[form.interval] ?? '',
            error: errors['repeat.interval'],
            focusNode: anchors.nodeOf('repeat.interval'),
            onTap: isOpen ? () => _pickInterval(context) : null,
          ),
          const SizedBox(height: 14),
          Focus(
            focusNode: anchors.nodeOf('repeat.weekdays'),
            skipTraversal: true,
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              label: 'On these days',
              hint: dayError,
              child: FormDays(
                days: form.weekdays,
                onToggle: isOpen
                    ? (day) => model.change(
                        'repeat.weekdays',
                        form.copyWith(
                          weekdays: form.weekdays.contains(day)
                              ? [
                                  for (final one in form.weekdays)
                                    if (one != day) one,
                                ]
                              : [...form.weekdays, day],
                        ),
                      )
                    : null,
              ),
            ),
          ),
          if (dayError != null) FormError(dayError),
          const SizedBox(height: 20),
          FormPick(
            label: 'Last date',
            value: _dayText(form.until),
            hint: 'Pick a date',
            help: 'Up to 12 months ahead',
            icon: LucideIcons.calendar,
            error: errors['repeat.until'],
            focusNode: anchors.nodeOf('repeat.until'),
            onTap: isOpen ? () => _pickUntil(context, ref) : null,
          ),
          if (preview.isNotEmpty) ...[
            const SizedBox(height: 12),
            Line(
              icon: LucideIcons.calendarDays,
              text: '$preview. People reply to each date separately.',
            ),
          ],
        ],
      ],
    );
  }

  static String _dayText(String day) =>
      isDay(day) ? formatDay('EEE, MMM d, y', utcDay(day)) : '';

  /// A day picked between [first] and [last], or null.
  Future<String?> _askDay(
    BuildContext context,
    WidgetRef ref, {
    required String day,
    required String first,
    required String last,
  }) async {
    DateTime date(String day) {
      final utc = utcDay(day);
      return DateTime(utc.year, utc.month, utc.day);
    }

    final shown = !isDay(day) || day.compareTo(first) < 0
        ? first
        : day.compareTo(last) > 0
        ? last
        : day;
    final picked = await showDatePicker(
      context: context,
      initialDate: date(shown),
      firstDate: date(first),
      lastDate: date(last),
      currentDate: date(_today(ref)),
    );
    if (picked == null) return null;
    return dayOf(
      DateTime.utc(picked.year, picked.month, picked.day).toIso8601String(),
    );
  }

  /// By the clock of the event's zone.
  String _today(WidgetRef ref) {
    final now = ref.read(eventsClockProvider)();
    return dayOf(
      wallIn(model.form.timezone, now) ?? now.toUtc().toIso8601String(),
    );
  }

  Future<void> _pickDate(
    BuildContext context,
    WidgetRef ref, {
    required bool isStart,
  }) async {
    final form = model.form;
    final today = _today(ref);
    final isPast = form.startDate.compareTo(today) < 0;
    final day = await _askDay(
      context,
      ref,
      day: isStart ? form.startDate : form.endDate,
      first: isStart && !isPast ? today : form.startDate,
      last: isStart
          ? addDays(today, 365 * _yearsAhead)
          : addDays(form.startDate, 60),
    );
    if (day == null) return;
    if (isStart) return model.setStartDate(day);
    model.change('end_date', model.form.copyWith(endDate: day));
  }

  Future<void> _pickUntil(BuildContext context, WidgetRef ref) async {
    final first = model.form.startDate;
    final day = await _askDay(
      context,
      ref,
      day: model.form.until,
      first: first,
      last: yearAfter(first),
    );
    if (day == null) return;
    model.change('repeat.until', model.form.copyWith(until: day));
  }

  Future<void> _pickTime(BuildContext context, {required bool isStart}) async {
    final time = isStart ? model.form.startTime : model.form.endTime;
    final [hour, minute, ...] = time.split(':').map(int.parse).toList();
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: hour, minute: minute),
      helpText: isStart ? 'Start time' : 'End time',
      // For typing it is wider than a small phone, and its OK is cut off.
      initialEntryMode: MediaQuery.sizeOf(context).width < 360
          ? TimePickerEntryMode.dialOnly
          : TimePickerEntryMode.dial,
    );
    if (picked == null) return;
    String two(int n) => '$n'.padLeft(2, '0');
    final text = '${two(picked.hour)}:${two(picked.minute)}';
    model.change(
      isStart ? 'start_time' : 'end_time',
      isStart
          ? model.form.copyWith(startTime: text)
          : model.form.copyWith(endTime: text),
    );
  }

  Future<void> _pickZone(BuildContext context, String? phone) async {
    final current = model.form.timezone;
    final others = {
      for (final zone in [current, model.start.timezone, phone ?? ''])
        if (zone.isNotEmpty && zoneCountry(zone) == null) zone,
    };
    final picked = await pickFrom<String>(
      context,
      title: 'Time zone',
      selected: current,
      groups: [
        if (others.isNotEmpty)
          (null, [for (final zone in others) (zone, zoneLabel(zone))]),
        for (final group in zoneGroups)
          (
            group.country,
            [for (final zone in group.zones) (zone.id, zone.label)],
          ),
      ],
    );
    if (picked == null) return;
    model.change('timezone', model.form.copyWith(timezone: picked));
  }

  static const _often = {1: 'Every week', 2: 'Every two weeks'};

  Future<void> _pickInterval(BuildContext context) async {
    final picked = await pickFrom<int>(
      context,
      title: 'How often',
      selected: model.form.interval,
      groups: [
        (null, [for (final one in _often.entries) (one.key, one.value)]),
      ],
    );
    if (picked == null) return;
    model.change('repeat.interval', model.form.copyWith(interval: picked));
  }

  Future<void> _setRepeats(BuildContext context, bool repeats) async {
    if (!repeats && model.losesDates) {
      final day = formatDay(
        'EEE, MMM d',
        utcDay(model.withoutRepeat.startDate),
      );
      final isSure = await showEventSheet<bool>(
        context,
        builder: (context) => EventSheet(
          title: 'Turn off repeating?',
          confirm: 'Turn off',
          back: 'Keep repeating',
          danger: true,
          onConfirm: () => Navigator.of(context).pop(true),
          children: [
            const SizedBox(height: 8),
            Text(
              'Only $day stays on. When you save, the later dates come off the '
              'calendar and anyone attending them is told they’re cancelled.',
              style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
            ),
          ],
        ),
      );
      if (isSure != true) return;
    }
    model.setRepeats(repeats);
  }
}

/// Asks for one of the values in [groups], each under its heading if it has one.
/// Null if none was picked.
Future<T?> pickFrom<T>(
  BuildContext context, {
  required String title,
  required T? selected,
  required List<(String?, List<(T, String)>)> groups,
}) => showEventSheet<T>(
  context,
  builder: (context) => EventSheet(
    title: title,
    confirm: null,
    back: null,
    children: [
      const SizedBox(height: 8),
      for (final (heading, choices) in groups) ...[
        if (heading != null) ForumSectionHeader(heading),
        for (final (value, label) in choices)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: PickRow(
              title: label,
              selected: value == selected,
              onTap: () => Navigator.of(context).pop(value),
            ),
          ),
      ],
    ],
  ),
);
