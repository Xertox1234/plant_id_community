/// What the host sees at the top of their event: that it has just gone live or
/// been changed, and how its photo is doing. The photo is sent after the event
/// is, so it can fail on its own; it is then still here to send again. Ported
/// from web/src/components/events/EventPhotoNotice.tsx.
library;

import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../shared/widgets/canopy_notice.dart';
import '../providers/host_actions.dart';
import '../providers/host_news.dart';
import '../providers/refresh_event.dart';
import '../services/event_photos.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import 'event_parts.dart';

const _live = 'Your event is live';
const _noThread = 'The forum thread wasn’t created';

/// How a photo ended, when there is no news to say it with.
enum _Ended {
  added('Your photo is added.'),
  removed('Your photo is removed.'),
  skipped('No photo added.'),
  notNew('The new photo wasn’t added.'),
  kept('The photo wasn’t changed.'),
  maybeAdded('We couldn’t confirm that the photo was added.'),
  maybeRemoved('We couldn’t confirm that the photo was removed.');

  const _Ended(this.text);

  final String text;
}

/// Nothing while there is nothing to say; otherwise with the gap below it.
class PhotoNotice extends ConsumerStatefulWidget {
  const PhotoNotice({
    super.key,
    required this.slug,
    required this.actions,
    required this.hasPhoto,
    required this.hasThread,
    this.onNews,
  });

  final String slug;

  /// What the host does on this page: only the newest is told, that or this.
  final HostActionsProvider actions;

  /// The event has a photo, whatever becomes of the one being sent.
  final bool hasPhoto;

  /// The event has a forum thread, seen by all or not.
  final bool hasThread;

  /// Called when there is news, for the page to bring this into view.
  final VoidCallback? onNews;

  @override
  ConsumerState<PhotoNotice> createState() => _PhotoNoticeState();
}

class _PhotoNoticeState extends ConsumerState<PhotoNotice> {
  /// Said until the page closes, and not again when it is next opened.
  HostNews? _news;
  _Ended? _ended;

  /// Why the photo picked instead of the failed one will not do.
  String? _problem;
  bool _isPicking = false;

  EventPhotos get _photos => ref.read(eventPhotosProvider.notifier);

  Future<void> _chooseAnother() async {
    if (_isPicking) return;
    _isPicking = true;
    // The page can close, or the account leave, with the picker open.
    final send = _photos.sender();
    try {
      final photo = await pickEventPhoto(ref.read(eventPhotoPickerProvider));
      if (photo == null) return;
      // It is about the one before, and this one can fail before a frame.
      if (mounted) setState(() => _problem = null);
      await send(widget.slug, photo);
    } on PhotoProblem catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } finally {
      _isPicking = false;
    }
  }

  void _giveUp(PhotoChange change, Object error) {
    final isUnsure = error is EventFailure && error.isUnconfirmed;
    setState(() {
      _problem = null;
      _ended = switch ((change.isRemoval, isUnsure)) {
        (true, true) => _Ended.maybeRemoved,
        (false, true) => _Ended.maybeAdded,
        (true, false) => _Ended.kept,
        (false, false) => widget.hasPhoto ? _Ended.notNew : _Ended.skipped,
      };
    });
    _photos.drop(widget.slug);
    // The server may have done it: the page shows which.
    if (isUnsure) {
      ref.read(refreshEventProvider)((slug: widget.slug, date: null));
    }
  }

  /// Takes in what is told once: [news], and that [photo] is saved.
  void _hear(HostNews? news, EventPhoto? photo) {
    if (news != null) {
      _news = news;
      _ended = null;
    }
    if (photo != null) {
      _ended = !photo.isSaved
          ? null
          : photo.change.isRemoval
          ? _Ended.removed
          : _Ended.added;
      if (photo.error == null) _problem = null;
    }
    final isSaved = photo?.isSaved ?? false;
    if (news == null && !isSaved) return;
    // Not now: the tree is being built.
    final (slug, photos) = (widget.slug, _photos);
    final pending = ref.read(pendingHostNewsProvider.notifier);
    final actions = ref.read(widget.actions.notifier);
    scheduleMicrotask(() {
      actions.clear();
      if (news != null) {
        pending.take(slug);
        if (mounted) widget.onNews?.call();
      }
      if (isSaved) photos.shown(slug);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(widget.actions, (_, said) {
      if (said == null) return;
      setState(() {
        _news = null;
        _ended = null;
      });
    });
    final photo = ref.watch(
      eventPhotosProvider.select((photos) => photos[widget.slug]),
    );
    _hear(
      ref.watch(pendingHostNewsProvider.select((news) => news[widget.slug])),
      photo,
    );
    // One was started since.
    if (widget.hasThread && _news == HostNews.publishedWithoutThread) {
      _news = HostNews.published;
    }
    final done = switch (_news) {
      HostNews.published => _live,
      HostNews.publishedWithoutThread => '$_live. $_noThread',
      HostNews.saved => 'Your changes are saved',
      _ => null,
    };
    final error = photo?.error;
    final Widget? notice;
    if (photo != null && error != null) {
      notice = _failed(photo.change, error, done);
    } else if (photo != null && photo.isSending) {
      final busy = photo.change.isRemoval
          ? 'Removing your photo…'
          : 'Adding your photo…';
      notice = CanopyNotice(
        icon: LucideIcons.image,
        message: done == null ? busy : '$done. $busy',
      );
    } else if (done != null) {
      notice = CanopyNotice(tone: CanopyNoticeTone.success, message: '$done.');
    } else if (_ended case final ended?) {
      notice = CanopyNotice(
        tone: ended == _Ended.added || ended == _Ended.removed
            ? CanopyNoticeTone.success
            : CanopyNoticeTone.info,
        message: ended.text,
      );
    } else if (_news == HostNews.unchanged) {
      notice = const CanopyNotice(message: 'You didn’t change anything.');
    } else {
      notice = null;
    }
    return notice == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: notice,
          );
  }

  Widget _failed(PhotoChange change, Object error, String? done) {
    final undone = change.isRemoval
        ? 'The photo wasn’t removed'
        : 'The photo wasn’t added';
    // Sending the same one again would not help.
    final (isUnusable, reason) = switch (error) {
      FileSystemException() => (true, 'That photo could no longer be read.'),
      EventFailure(code: 'invalid') || EventFailure(status: 413)
          when !change.isRemoval =>
        (true, 'The server couldn’t use that photo.'),
      _ => (false, eventErrorText(error)),
    };
    final why = _problem ?? reason;
    final hasNoThread = _news == HostNews.publishedWithoutThread;
    return Trouble(
      icon: null,
      title: hasNoThread ? _live : done ?? undone,
      lines: [
        done == null ? why : '$undone. $why',
        // The button is for the photo: the thread's is in its own box.
        if (hasNoThread) '$_noThread.',
      ],
      action: isUnusable ? 'Choose another' : 'Try again',
      onAction: isUnusable
          ? _chooseAnother
          : () => _photos.send(widget.slug, change),
      other: change.isRemoval ? 'Keep the photo' : 'Skip the photo',
      onOther: () => _giveUp(change, error),
    );
  }
}
