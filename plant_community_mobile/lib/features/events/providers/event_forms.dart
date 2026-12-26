/// The event forms being filled in, apart from their pages: what is in each,
/// what is wrong with it, and sending it. Ported from
/// web/src/components/events/EventForm.tsx, CreateEventPage.tsx and
/// EditEventPage.tsx.
library;

import 'dart:async';
import 'dart:convert' show jsonEncode;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../models/event.dart';
import '../services/event_photos.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import '../utils/event_form.dart';
import '../utils/form_text.dart';
import 'events_providers.dart';
import 'host_news.dart';
import 'refresh_event.dart';

/// Keeps a form alive while its page is replaced: coming back from sign-in can
/// build that anew. Nothing here outlives the app.
final eventFormsProvider = Provider<EventForms>((ref) {
  final forms = EventForms._(ref);
  // Not `ref.listen`, which waits while nobody looks: another account must
  // never be shown the form of the one before.
  final viewer = ref.container.listen(forumViewerProvider, (_, viewer) {
    if (viewer != null) forms._onSignedIn(viewer);
  });
  ref.onDispose(viewer.close);
  return forms;
});

class EventForms {
  EventForms._(this._ref);

  final Ref _ref;

  /// By the event's slug; null for a new event.
  final Map<String?, EventFormModel> _open = {};

  /// The form being filled in for [slug], for one more page to show. Null if
  /// there is none, or [viewer] is another account. They can be signed out: the
  /// page can be back before the account is.
  EventFormModel? resume(String? slug, String? viewer) {
    final form = _open[slug];
    if (form == null || viewer != null && form.viewer != viewer) return null;
    form._pages++;
    return form;
  }

  /// A new form for [viewer], filled in with [start]: for a new event, or for
  /// [event].
  EventFormModel begin({
    required String viewer,
    required EventOptions options,
    required EventFormState start,
    EventDetail? event,
  }) {
    _open[event?.slug]?.close();
    return _open[event?.slug] = EventFormModel._(
      this,
      viewer: viewer,
      options: options,
      start: start,
      event: event,
    ).._pages = 1;
  }

  /// A page of [form] is gone. The form goes with the last one, unless its owner
  /// is signing in again to come back to it.
  void leave(EventFormModel form) {
    form._pages--;
    if (form._pages > 0 || form.isSigningIn && form.isChanged) return;
    form.close();
  }

  void _onSignedIn(String viewer) {
    for (final form in [..._open.values]) {
      form._onSignedIn(isOwner: form.viewer == viewer);
      if (form._pages > 0) continue;
      // Sign-in was left for another page. Not now, though: the form's page can
      // be on its way back.
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (form._pages == 0) form.close();
        })
        ..ensureVisualUpdate();
    }
  }
}

/// Where a form that was sent leads: to the event [slug].
typedef EventFormSent = ({String slug});

/// What the page has to bring into view: the first of [fields] that it shows, or
/// else its top, and [text] to be announced.
typedef EventFormPointer = ({List<String> fields, String text});

const _schedulePart = [
  'all_day',
  'start_date',
  'start_time',
  'end_date',
  'end_time',
  'timezone',
  'repeat',
];
const _placePart = [
  'place',
  'venue_name',
  'address',
  'city',
  'region',
  'country',
  'online_url',
];

/// Whether an answer about the input [name] still stands once [changed] is
/// another.
bool _isAbout(String name, String changed) {
  bool isIn(List<String> part, String name) => part.any(name.startsWith);
  return name == changed ||
      [
        _schedulePart,
        _placePart,
      ].any((part) => isIn(part, name) && isIn(part, changed));
}

/// One form, for a new event or for [event]. It belongs to [viewer] alone.
class EventFormModel extends ChangeNotifier {
  EventFormModel._(
    this._forms, {
    required this.viewer,
    required this.options,
    required this.start,
    required this.event,
  }) : _form = start,
       _lastStart = start.startDate,
       _lock = event == null ? null : lockOf(event);

  final EventForms _forms;
  final String viewer;
  final EventOptions options;

  /// As it opened.
  final EventFormState start;

  /// The event being edited, as it was read. Null for a new one.
  final EventDetail? event;

  /// Set as its owner goes to sign in again.
  bool isSigningIn = false;

  /// How many pages show it: for a moment two do, as one replaces the other.
  int _pages = 0;
  bool _isClosed = false;

  Ref get _ref => _forms._ref;
  bool get isEdit => event != null;

  // -------------------------------------------------------------------------
  // What is in it

  EventFormState _form;
  EventFormState get form => _form;

  PhotoChange? _photo;

  /// What is to become of the photo. The form has its file until it is sent.
  PhotoChange? get photo => _photo;

  ScheduleLock? _lock;
  ScheduleLock? get lock => _lock;

  /// The last full first date: see [moveStart].
  String _lastStart;

  /// The form before and after its repeat was turned off, to turn it back on.
  ({EventFormState before, EventFormState after})? _stopped;

  /// Whether there is anything to lose.
  bool get isChanged => _photo != null || _form != start || isUnsure;

  /// Puts [next] in the form, where [name] is the input that changed. What is
  /// being sent is not to be changed under way.
  void change(String name, EventFormState next) {
    if (_isSending) return;
    _form = next;
    _refused.removeWhere((field, _) => _isAbout(field, name));
    notifyListeners();
  }

  void setStartDate(String day) {
    if (_isSending) return;
    final next = moveStart(_form, day, _lastStart);
    if (isDay(day)) _lastStart = day;
    change('start_date', next);
  }

  /// Whether turning the repeat off takes dates off the calendar.
  bool get losesDates {
    final event = this.event;
    return event?.repeat != null &&
        event?.nextDate != null &&
        event!.upcomingDatesCount > 1;
  }

  /// The form as it is once its repeat is off: see [stopRepeat].
  EventFormState get withoutRepeat => stopRepeat(_form, start, event?.nextDate);

  /// Ask first, if it [losesDates].
  void setRepeats(bool repeats) {
    if (_isSending) return;
    if (event?.repeat == null) {
      return change('repeat', _form.copyWith(repeats: repeats));
    }
    if (!repeats) {
      final after = withoutRepeat;
      _stopped = (before: _form, after: after);
      if (isDay(after.startDate)) _lastStart = after.startDate;
      return change('repeat', after);
    }
    var next = _form.copyWith(repeats: true);
    // Dates put in since stay.
    if (_stopped case (
      :final before,
      :final after,
    ) when _spanOf(_form) == _spanOf(after)) {
      next = _withSpan(next, before);
      _lastStart = before.startDate;
    }
    change('repeat', next);
  }

  static Record _spanOf(EventFormState form) =>
      (form.startDate, form.startTime, form.endDate, form.endTime);

  static EventFormState _withSpan(EventFormState form, EventFormState from) =>
      form.copyWith(
        startDate: from.startDate,
        startTime: from.startTime,
        endDate: from.endDate,
        endTime: from.endTime,
      );

  /// [form] with the dates it opened with.
  EventFormState _withStartDates(EventFormState form) =>
      _withSpan(form, start).copyWith(
        allDay: start.allDay,
        timezone: start.timezone,
        repeats: start.repeats,
        interval: start.interval,
        weekdays: start.weekdays,
        until: start.until,
      );

  /// Takes [change] and its file, and lets go of the one before. Null leaves the
  /// event's photo as it is.
  void setPhoto(PhotoChange? change) {
    if (_isSending || _isClosed) return discardEventPhoto(change);
    if (change != _photo) discardEventPhoto(_photo);
    _photo = change;
    _photoProblem = null;
    notifyListeners();
  }

  bool _isPicking = false;

  /// While a photo is chosen and made smaller. The form waits for it.
  bool get isPicking => _isPicking;

  String? _photoProblem;

  /// Why the last file chosen is not the photo. The one there was stays.
  String? get photoProblem => _photoProblem;

  Future<void> pickPhoto() async {
    if (_isPicking || _isSending) return;
    _isPicking = true;
    _photoProblem = null;
    notifyListeners();
    try {
      final picked = await pickEventPhoto(_ref.read(eventPhotoPickerProvider));
      if (picked != null) setPhoto(picked);
    } on PhotoProblem catch (e) {
      _photoProblem = e.message;
    }
    _isPicking = false;
    notifyListeners();
  }

  /// [bad] was picked, but it cannot be shown.
  void refusePhoto(PhotoChange bad) {
    if (_photo != bad) return;
    setPhoto(null);
    _photoProblem = 'That photo can’t be opened. Pick another one.';
    notifyListeners();
  }

  // -------------------------------------------------------------------------
  // What is wrong

  /// The inputs found wrong at the last press: others wait for the next one.
  Set<String> _flagged = const {};
  Map<String, String> _refused = {};
  String? _failure;

  /// Why it could not be sent, when that is about no input.
  String? get failure => _failure;

  Map<String, String> get _wrong {
    final wrong = check(_form);
    // Nothing the host could do about those that are closed.
    if (_lock != null) wrong.removeWhere((name, _) => isSchedule(name));
    return wrong;
  }

  /// The message for each input, by the API's name for it.
  Map<String, String> get errors {
    final wrong = _wrong;
    return {..._refused, for (final name in _flagged) name: ?wrong[name]};
  }

  EventFormPointer? _pointer;

  /// What the page has to show now. Asked for once.
  EventFormPointer? takePointer() {
    final pointer = _pointer;
    _pointer = null;
    return pointer;
  }

  void _pointAt(Iterable<String> fields) => _pointer = (
    fields: [...fields],
    text: countText(fields.length, isEdit: isEdit),
  );

  void _fail(String text) {
    _failure = text;
    _pointer = (fields: const [], text: text);
  }

  // -------------------------------------------------------------------------
  // Sending

  bool _isSending = false;
  bool get isSending => _isSending;

  EventFormSent? _sent;

  /// Not null once it was sent: the form is done.
  EventFormSent? get sent => _sent;

  /// The key of each content sent to be published. Sent again as it was, it is
  /// the same event to the server, whatever was tried in between.
  final Map<String, String> _keys = {};

  /// Those that may be live although nothing said so.
  final Set<String> _unconfirmed = {};

  /// What a save that got no answer sent. The event may have these by now, so
  /// they go again even if the host has since put them back as they were.
  Set<String> _unanswered = {};
  bool _isSaveUnconfirmed = false;

  /// It may have gone through, but nothing said so.
  bool get isUnsure => _unconfirmed.isNotEmpty || _isSaveUnconfirmed;

  /// Sends the form if nothing is wrong with it. Never throws: the outcome is
  /// here to read.
  Future<void> send() async {
    // The second of two quick presses.
    if (_isSending || _isPicking || _isClosed || _sent != null) return;
    _failure = null;
    _refused = {};
    final wrong = _wrong.keys;
    _flagged = {...wrong};
    if (_flagged.isNotEmpty) {
      _pointAt(_flagged);
      return notifyListeners();
    }
    _isSending = true;
    notifyListeners();
    // Taken now: they are this account's.
    final sendPhoto = _ref.read(eventPhotosProvider.notifier).sender();
    final changes = _ref.read(eventChangesProvider.notifier);
    final event = this.event;
    try {
      final (slug, news) = event == null
          ? await _publish(changes)
          : await _save(event, changes);
      if (_photo case final photo?) unawaited(sendPhoto(slug, photo));
      _photo = null;
      if (changes.isFor(viewer)) {
        _ref.read(pendingHostNewsProvider.notifier).tell(slug, news);
      }
      _sent = (slug: slug);
    } catch (error) {
      _refuse(error);
    }
    _isSending = false;
    // It was left meanwhile.
    if (_isClosed) return discardEventPhoto(_photo);
    notifyListeners();
  }

  Future<(String, HostNews)> _publish(EventChanges changes) async {
    final body = toBody(_form);
    final content = jsonEncode(body);
    final key = _keys[content] ??= const Uuid().v4();
    final EventDetail event;
    try {
      final api = _ref.read(eventsApiProvider);
      event = (await api.create(body, key: key)).event;
    } catch (error) {
      if (error is EventFailure) {
        if (error.isUnconfirmed) _unconfirmed.add(content);
        // Refused for what it says, it is not live. Any other refusal comes
        // before the server looks for an earlier one.
        if (error.status == 400) _unconfirmed.remove(content);
      }
      if (isForbidden(error)) _ref.invalidate(eventOptionsProvider(viewer));
      rethrow;
    }
    if (changes.isFor(viewer)) {
      // For the lists: it is new to them, and so may its city be.
      changes.add(EventReplaced(event));
      _ref.invalidate(eventOptionsProvider(viewer));
    }
    return (event.slug, HostNews.published);
  }

  Future<(String, HostNews)> _save(
    EventDetail event,
    EventChanges changes,
  ) async {
    final body = toBody(_form);
    final changed = {
      for (final name in _unanswered) name: body[name],
      ...changedBody(toBody(start), body),
    };
    if (changed.isEmpty) {
      return (event.slug, _photo == null ? HostNews.unchanged : HostNews.photo);
    }
    final api = _ref.read(eventsApiProvider);
    final mark = changes.mark();
    final EventDetail saved;
    try {
      saved = await api.update(event.slug, changed);
    } catch (error) {
      if (error is EventFailure) {
        if (error.isUnconfirmed) {
          _isSaveUnconfirmed = true;
          _unanswered = {...changed.keys};
        }
        if (error.kind == FailureKind.gone && changes.isFor(viewer)) {
          changes.add(EventRemoved(event.slug));
        }
      }
      rethrow;
    }
    if (changes.isFor(viewer)) {
      final now = await eventAfterWrite(
        saved,
        changes,
        mark,
        () => fetchEvent(api, changes, saved.slug, viewer),
      );
      if (now != null && changes.isFor(viewer)) changes.add(EventReplaced(now));
    }
    return (saved.slug, HostNews.saved);
  }

  void _refuse(Object error) {
    final code = error is EventFailure ? error.code : null;
    final lock = switch (code) {
      'event_cancelled' => ScheduleLock.cancelled,
      'event_over' => ScheduleLock.over,
      _ => null,
    };
    if (event case final event? when lock != null) {
      _lock = lock;
      _form = _withStartDates(_form);
      _lastStart = start.startDate;
      // The form took its dates back, so they are not to be sent again.
      _unanswered.removeWhere(isSchedule);
      final hasMore = _photo != null || _form != start;
      _fail(lockedSinceText(lock, hasMore: hasMore));
      // Its page still shows it as it was.
      if (_ref.read(forumViewerProvider) == viewer) {
        _ref.read(refreshEventProvider)((slug: event.slug, date: null));
      }
      return;
    }
    _refused = error is EventFailure ? {...error.fields} : {};
    if (_refused.isNotEmpty) return _pointAt(_refused.keys);
    _fail(isEdit ? saveErrorText(error) : publishErrorText(error));
  }

  void _onSignedIn({required bool isOwner}) {
    if (isOwner) {
      isSigningIn = false;
      _failure = null;
    } else {
      close();
    }
    // Not now: a page can be building.
    scheduleMicrotask(notifyListeners);
  }

  /// Lets go of the form for good, and of its photo. What is under way goes on:
  /// if it is saved after all, its photo goes with it.
  void close() {
    if (_isClosed) return;
    _isClosed = true;
    if (_forms._open[event?.slug] == this) _forms._open.remove(event?.slug);
    if (!_isSending) discardEventPhoto(_photo);
  }

  bool get isClosed => _isClosed;
}
