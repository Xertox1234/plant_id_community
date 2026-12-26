/// An event's photo on its way to the server, or being taken off it. It is sent
/// once the event itself is saved, while the host moves on to its page, so it is
/// kept here rather than in a page: it outlives every one of them until it is
/// saved or given up. Ported from web/src/utils/eventCover.ts.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../services/api_service.dart' show ApiException;
import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../../forum/services/forum_image_picker.dart';
import '../../forum/services/forum_photo_downscale.dart';
import '../models/event.dart';
import '../providers/events_providers.dart';
import 'events_api.dart';

part 'event_photos.g.dart';

// ---------------------------------------------------------------------------
// Files

/// A new photo, or the saved one taken off.
@immutable
class PhotoChange {
  /// [path] is a file of the app's own: see [pickEventPhoto].
  const PhotoChange.to(String this.path);

  const PhotoChange.remove() : path = null;

  final String? path;

  bool get isRemoval => path == null;

  @override
  bool operator ==(Object other) => other is PhotoChange && other.path == path;

  @override
  int get hashCode => path.hashCode;
}

/// Why a picked file cannot be the photo, in words for the member.
class PhotoProblem implements Exception {
  const PhotoProblem(this.message);

  final String message;

  @override
  String toString() => 'PhotoProblem: $message';
}

/// Override in tests: the real one opens the phone's own picker.
final eventPhotoPickerProvider = Provider<ForumImagePicker>(
  (_) => const DeviceForumImagePicker(),
);

/// A photo picked and made small enough by [picker], or null if the member
/// picked none. Throws a [PhotoProblem].
///
/// It is copied into the app's own temporary folder, since the phone may clear
/// the picker's file before the photo is sent again. The copy is the caller's to
/// [discardEventPhoto], until it is given to [EventPhotos.send].
Future<PhotoChange?> pickEventPhoto(ForumImagePicker picker) async {
  String? picked;
  Directory? folder;
  try {
    picked = await picker.pickImagePath();
    if (picked == null) return null;
    final extension = await _extensionOf(picked);
    if (extension == null) {
      throw const PhotoProblem(
        'That file can’t be used. Pick a JPEG, PNG, GIF or WebP.',
      );
    }
    folder = await Directory.systemTemp.createTemp(_folderPrefix);
    // Not the member's own name for it, which may say something about them.
    final copy = p.join(folder.path, 'photo.$extension');
    await File(picked).copy(copy);
    return PhotoChange.to(copy);
  } on PhotoProblem {
    rethrow;
  } on ApiException catch (e) {
    throw PhotoProblem(e.message);
  } catch (_) {
    if (folder != null) _delete(folder);
    throw const PhotoProblem('Couldn’t open that photo. Try again.');
  } finally {
    if (picked != null) await discardForumPhotoCopy(picked);
  }
}

const _folderPrefix = 'event_photo_';

/// By the file's first bytes, for the kinds the server takes: it goes by the
/// name, and a picked file's name is not reliable.
Future<String?> _extensionOf(String path) async {
  final head = [await for (final chunk in File(path).openRead(0, 12)) ...chunk];
  final text = String.fromCharCodes(head);
  if (text.startsWith('\xFF\xD8\xFF')) return 'jpg';
  if (text.startsWith('\x89PNG')) return 'png';
  if (text.startsWith('GIF8')) return 'gif';
  if (text.startsWith('RIFF') && text.startsWith('WEBP', 8)) return 'webp';
  return null;
}

/// Deletes the copy [pickEventPhoto] made. Nothing for a removal, or a file that
/// is gone or not ours.
void discardEventPhoto(PhotoChange? change) {
  final path = change?.path;
  if (path == null) return;
  final folder = File(path).parent;
  if (p.basename(folder.path).startsWith(_folderPrefix)) _delete(folder);
}

void _delete(Directory folder) {
  try {
    folder.deleteSync(recursive: true);
  } on FileSystemException {
    // Temporary storage: the system clears what is left.
  }
}

// ---------------------------------------------------------------------------
// Sending

/// How the last change to an event's photo is doing: being sent, failed with
/// [error], or saved.
@immutable
class EventPhoto {
  const EventPhoto(this.change, {this.error, this.isSaved = false});

  final PhotoChange change;
  final Object? error;

  /// Its file is gone by then.
  final bool isSaved;

  bool get isSending => error == null && !isSaved;
}

/// The photos of the member's events, by slug, until they are saved and shown or
/// given up. Whoever signs out or in lets go of all of them.
///
/// It owns the file of every change it is given.
@Riverpod(keepAlive: true)
class EventPhotos extends _$EventPhotos {
  /// The change each event's request is for. It can be one given up since.
  final Map<String, PhotoChange> _sending = {};

  /// The latest choice made while another is under way.
  final Map<String, PhotoChange> _waiting = {};

  /// Goes up when an account's photos are forgotten: what was under way is not
  /// its successor's.
  int _run = 0;

  @override
  Map<String, EventPhoto> build() {
    // Not `ref.listen`, which waits while nobody looks at the photos: their
    // files have to go now.
    final viewer = ref.container.listen(
      forumViewerProvider,
      (_, _) => _forget(),
    );
    ref.onDispose(viewer.close);
    return const {};
  }

  /// Sends [change], after the one under way if there is one. Never throws: a
  /// failure is kept with the photo, to send it again.
  Future<void> send(String slug, PhotoChange change) async {
    final run = _currentRun();
    final current = _sending[slug];
    if (current != null) {
      final later = change == current ? null : change;
      final before = _waiting.remove(slug);
      if (before != later) discardEventPhoto(before);
      if (later != null) _waiting[slug] = later;
      _show(slug, EventPhoto(change));
      return;
    }

    final failed = state[slug]?.change;
    if (failed != change) discardEventPhoto(failed);
    PhotoChange? next = change;
    while (next != null) {
      final now = next;
      _sending[slug] = now;
      _show(slug, EventPhoto(now));
      final changes = ref.read(eventChangesProvider.notifier);
      final mark = changes.mark();
      EventDetail? saved;
      Object? error;
      try {
        final api = ref.read(eventsApiProvider);
        final path = now.path;
        saved = await (path == null
            ? api.removeCover(slug)
            : api.setCover(slug, path));
      } catch (e) {
        error = e;
      }
      if (!ref.mounted || run != _currentRun()) {
        discardEventPhoto(now);
        return;
      }

      _sending.remove(slug);
      next = _waiting.remove(slug);
      final isGivenUp = !state.containsKey(slug);
      final isGone = error is EventFailure && error.kind == FailureKind.gone;
      if (error == null || isGone || isGivenUp || next != null) {
        discardEventPhoto(now);
      }
      if (saved != null) _tell(changes, mark, saved);
      if (isGone) {
        discardEventPhoto(next);
        _show(slug, null);
        changes.add(EventRemoved(slug));
        return;
      }
      if (next != null || isGivenUp && error != null) continue;
      _show(slug, EventPhoto(now, error: error, isSaved: error == null));
    }
  }

  /// [send] for an event still being published or saved. If its account leaves
  /// meanwhile, the photo is only let go of.
  Future<void> Function(String slug, PhotoChange change) sender() {
    final run = _currentRun();
    return (slug, change) async {
      if (ref.mounted && run == _currentRun()) return send(slug, change);
      discardEventPhoto(change);
    };
  }

  /// The page has said that the photo is saved. Nothing for one that is not.
  void shown(String slug) {
    if (state[slug]?.isSaved ?? false) _show(slug, null);
  }

  /// Gives the photo up. A request under way still ends, and tells if it saved
  /// the photo after all.
  void drop(String slug) {
    discardEventPhoto(_waiting.remove(slug));
    final change = state[slug]?.change;
    if (change != _sending[slug]) discardEventPhoto(change);
    _show(slug, null);
  }

  void _show(String slug, EventPhoto? photo) => state = photo == null
      ? ({...state}..remove(slug))
      : {...state, slug: photo};

  /// Only the photo is taken from [saved]: the rest of the event may have been
  /// edited since the server read it.
  void _tell(EventChanges changes, int mark, EventDetail saved) {
    final now = eventWithChanges(saved, changes.since(mark));
    if (now == null) return;
    final url = saved.coverUrl;
    changes.add(
      EventReplaced(now.copyWith(coverUrl: url, clearCoverUrl: url == null)),
    );
  }

  /// Hears of a change of account first, if there was one just now.
  int _currentRun() {
    ref.read(forumViewerProvider);
    return _run;
  }

  void _forget() {
    _run++;
    _waiting.values.forEach(discardEventPhoto);
    for (final MapEntry(:key, :value) in state.entries) {
      // The request under way lets go of its own.
      if (value.change != _sending[key]) discardEventPhoto(value.change);
    }
    _waiting.clear();
    _sending.clear();
    state = const {};
  }
}
