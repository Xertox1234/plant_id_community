/// Sends what is in an event form, and remembers what may have gone through
/// although nothing said so. Ported from
/// web/src/components/events/EventForm.tsx, CreateEventPage.tsx and
/// EditEventPage.tsx.
library;

import 'dart:async';
import 'dart:convert' show jsonEncode;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/event.dart';
import '../services/event_photos.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import '../utils/event_form.dart';
import 'events_providers.dart';
import 'host_news.dart';

/// For one form of [viewer], which opened as [start]: for a new event, or for
/// [event].
class EventFormSender {
  EventFormSender(
    this._ref, {
    required this.viewer,
    required this.start,
    required this.event,
  });

  final Ref _ref;
  final String viewer;
  final EventFormState start;
  final EventDetail? event;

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

  /// Lets go of the dates that a save without an answer sent.
  void forgetSchedule() => _unanswered.removeWhere(isSchedule);

  /// Sends [form], and then [photo] on its way without waiting for that. The
  /// event's page is told what there is to say. It answers with the event's
  /// slug, and throws what the server refused.
  Future<String> send(EventFormState form, PhotoChange? photo) async {
    // Taken now: they are this account's.
    final sendPhoto = _ref.read(eventPhotosProvider.notifier).sender();
    final changes = _ref.read(eventChangesProvider.notifier);
    final event = this.event;
    final (slug, news) = event == null
        ? await _publish(form, changes)
        : await _save(event, form, changes, hasPhoto: photo != null);
    if (photo != null) unawaited(sendPhoto(slug, photo));
    if (news != null && changes.isFor(viewer)) {
      _ref.read(pendingHostNewsProvider.notifier).tell(slug, news);
    }
    return slug;
  }

  /// Without news when the page's notice of the failed thread has it.
  Future<(String, HostNews?)> _publish(
    EventFormState form,
    EventChanges changes,
  ) async {
    final body = toBody(form);
    final content = jsonEncode(body);
    final key = _keys[content] ??= const Uuid().v4();
    // Beside the event, not part of it: in another forum it is the same event,
    // which must keep its key.
    final forum = form.thread ? form.forum : '';
    final CreatedEvent created;
    try {
      final api = _ref.read(eventsApiProvider);
      created = await api.create({
        ...body,
        if (forum.isNotEmpty) 'forum': forum,
      }, key: key);
    } catch (error) {
      if (error is EventFailure) {
        if (error.isUnconfirmed) _unconfirmed.add(content);
        // Refused for what it says, it is not live. Any other refusal, such as
        // of the forum, comes before the server looks for an earlier one.
        if (error.status == 400 && !error.fields.containsKey('forum')) {
          _unconfirmed.remove(content);
        }
      }
      if (isForbidden(error)) _ref.invalidate(eventOptionsProvider(viewer));
      rethrow;
    }
    final event = created.event;
    if (changes.isFor(viewer)) {
      // For the lists: it is new to them, and so may its city be.
      changes.add(EventReplaced(event));
      _ref.invalidate(eventOptionsProvider(viewer));
      if (created.threadError case final error?) {
        _ref.read(pendingThreadFailuresProvider.notifier).tell(event.slug, (
          code: error.code,
          forum: forum,
        ));
      }
    }
    // What says that the thread failed says that the event is live. It is shown
    // while one can still be started.
    final isSaid =
        created.threadError != null &&
        event.discussion?.state == DiscussionState.available;
    return (event.slug, isSaid ? null : HostNews.published);
  }

  Future<(String, HostNews)> _save(
    EventDetail event,
    EventFormState form,
    EventChanges changes, {
    required bool hasPhoto,
  }) async {
    final body = toBody(form);
    final changed = {
      for (final name in _unanswered) name: body[name],
      ...changedBody(toBody(start), body),
    };
    if (changed.isEmpty) {
      return (event.slug, hasPhoto ? HostNews.photo : HostNews.unchanged);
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
}
