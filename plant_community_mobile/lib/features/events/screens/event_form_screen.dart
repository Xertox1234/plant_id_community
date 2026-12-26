import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../auth/return_address.dart';
import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../../forum/widgets/forum_style.dart';
import '../models/event.dart';
import '../providers/event_forms.dart';
import '../providers/events_providers.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import '../utils/event_form.dart';
import '../utils/events_clock.dart';
import '../utils/viewer_zone.dart';
import '../widgets/event_parts.dart';
import '../widgets/event_sheets.dart';
import '../widgets/form_body.dart';
import '../widgets/form_dock.dart';
import '../widgets/form_fields.dart';

/// The form for a new event, or for one the viewer hosts. What is in it is kept
/// in an [EventFormModel]: this page can be built anew under it.
class EventFormScreen extends ConsumerStatefulWidget {
  const EventFormScreen.create({super.key}) : slug = null;

  const EventFormScreen.edit(String this.slug, {super.key});

  /// Null for a new event.
  final String? slug;

  @override
  ConsumerState<EventFormScreen> createState() => _EventFormScreenState();
}

/// Why there is no form to show.
enum _Missing { premium, event }

class _EventFormScreenState extends ConsumerState<EventFormScreen> {
  final _anchors = FormAnchors();
  final _scroll = ScrollController();
  late final EventForms _forms;

  EventFormModel? _model;
  _Missing? _missing;
  Object? _error;

  /// Goes up with each load: only the last one counts.
  int _loads = 0;
  bool _isAsking = false;
  bool _isDone = false;

  bool get _isEdit => widget.slug != null;
  String? get _viewer => ref.read(forumViewerProvider);

  @override
  void initState() {
    super.initState();
    _forms = ref.read(eventFormsProvider);
    final open = _forms.resume(widget.slug, _viewer);
    if (open != null) {
      _show(open);
    } else {
      // Not now: reading an event can change what other pages show.
      scheduleMicrotask(_load);
    }
  }

  @override
  void dispose() {
    _letGo();
    _anchors.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _show(EventFormModel model) {
    _model = model..addListener(_onModel);
  }

  void _letGo() {
    final model = _model;
    if (model == null) return;
    _model = null;
    model.removeListener(_onModel);
    _forms.leave(model);
  }

  Future<void> _load() async {
    if (!mounted) return;
    final viewer = _viewer;
    final load = ++_loads;
    bool isStale() => !mounted || load != _loads || viewer != _viewer;
    setState(() {
      _error = null;
      _missing = null;
    });
    if (viewer == null) return;
    try {
      final api = ref.read(eventsApiProvider);
      final slug = widget.slug;
      // Who may host can have changed since the list asked.
      final known = slug == null
          ? null
          : ref.read(eventOptionsProvider(viewer)).value;
      final options = known ?? await api.options();
      if (isStale()) return;
      if (slug == null) {
        if (!options.canCreate) {
          return setState(() => _missing = _Missing.premium);
        }
        final zone = await ref.read(viewerZoneProvider.future) ?? '';
        if (isStale()) return;
        final now = ref.read(eventsClockProvider)();
        _begin(viewer, options, emptyForm(now, zone));
        return;
      }
      final event = await ref.read(freshEventProvider)(slug, viewer);
      if (isStale()) return;
      if (!event.canEdit) return _goToEvent(event.slug);
      _begin(viewer, options, fromEvent(event), event);
    } catch (error) {
      if (isStale()) return;
      final isGone = error is EventFailure && error.kind == FailureKind.gone;
      setState(() {
        if (isGone && _isEdit) {
          _missing = _Missing.event;
        } else {
          _error = error;
        }
      });
    }
  }

  void _begin(
    String viewer,
    EventOptions options,
    EventFormState start, [
    EventDetail? event,
  ]) => setState(
    () => _show(
      _forms.begin(
        viewer: viewer,
        options: options,
        start: start,
        event: event,
      ),
    ),
  );

  void _onModel() {
    final model = _model;
    if (!mounted || model == null) return;
    // Another account has signed in: a form of its own.
    if (model.isClosed && model.sent == null && model.viewer != _viewer) {
      setState(_letGo);
      unawaited(_load());
      return;
    }
    setState(() {});
    final pointer = model.takePointer();
    if (pointer == null) return;
    // Once what is wrong has been laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) => _point(pointer));
  }

  void _point(EventFormPointer pointer) {
    final model = _model;
    if (!mounted || model == null) return;
    SemanticsService.sendAnnouncement(
      View.of(context),
      pointer.text,
      Directionality.of(context),
      assertiveness: Assertiveness.assertive,
    );
    if (pointer.fields.isEmpty) return;
    final first = shownFields(
      model.form,
    ).where(pointer.fields.contains).firstOrNull;
    if (first != null &&
        pointer.fields.every(shownFields(model.form).contains)) {
      return _anchors.goTo(first);
    }
    // One that is not on the form is said at the top.
    FocusManager.instance.primaryFocus?.unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _send() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await _model?.send();
  }

  // -------------------------------------------------------------------------
  // Leaving

  bool get _isGuarded {
    final model = _model;
    return model != null &&
        !model.isClosed &&
        model.sent == null &&
        (model.isChanged || model.isSending);
  }

  Future<void> _leave() async {
    final model = _model;
    if (_isGuarded && model != null) {
      if (_isAsking) return;
      _isAsking = true;
      final isSure = await showEventSheet<bool>(
        context,
        builder: (_) => LeaveFormSheet(model: model),
      );
      _isAsking = false;
      // It can have been sent, or be another account's, by now.
      if (isSure != true || !mounted || model != _model || !_isGuarded) return;
    }
    model?.close();
    _pop();
  }

  void _pop() =>
      context.canPop() ? context.pop() : context.go(AppRoutes.events);

  /// Shows the event in place of the form.
  void _goToEvent(String slug) {
    if (_isDone) return;
    _isDone = true;
    final router = GoRouter.of(context);
    final page = eventPath(slug);
    if (_isEdit && router.canPop()) {
      // Mostly its page is right under this one.
      router.pop();
      if (router.state.uri.path == page) return;
      unawaited(router.push(page));
    } else {
      unawaited(router.pushReplacement(page));
    }
  }

  Future<void> _signIn() async {
    final model = _model;
    model?.isSigningIn = true;
    final slug = widget.slug;
    await pushSignIn(
      context,
      from: slug == null ? newEventPath : editEventPath(slug),
    );
    // Back again without signing in.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      model?.isSigningIn = false;
    }
  }

  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final viewer = ref.watch(forumViewerProvider);
    ref.listen(forumViewerProvider, (_, _) {
      if (_model == null) unawaited(_load());
    });
    // The phone's own zone is offered with the others.
    ref.watch(viewerZoneProvider);
    final model = _model;
    final sent = model?.sent;
    if (sent != null && (ModalRoute.isCurrentOf(context) ?? true)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _goToEvent(sent.slug);
      });
    }
    return PopScope(
      canPop: !_isGuarded,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leave());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Close',
            icon: const Icon(LucideIcons.x),
            onPressed: _leave,
          ),
          titleSpacing: 0,
          title: Text(_isEdit ? 'Edit event' : 'Create event'),
        ),
        body: SafeArea(
          bottom: false,
          child: model == null
              ? _instead(viewer)
              : SingleChildScrollView(
                  controller: _scroll,
                  // The button is under the keyboard.
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: FormBody(
                    // Its inputs keep what was typed: not for another form.
                    key: ObjectKey(model),
                    model: model,
                    anchors: _anchors,
                  ),
                ),
        ),
        bottomNavigationBar: model == null
            ? null
            : FormDock(
                model: model,
                isSignedOut: viewer == null,
                onSend: _send,
                onSignIn: _signIn,
              ),
      ),
    );
  }

  Widget _instead(String? viewer) {
    final error = _error;
    void toList() => context.go(AppRoutes.events);
    if (viewer == null) {
      return _Instead(
        icon: LucideIcons.userRound,
        title: _isEdit
            ? 'Sign in to edit this event'
            : 'Sign in to host events',
        body: _isEdit
            ? 'Only its host can change it.'
            : 'Hosting events comes with a premium account.',
        action: 'Sign in',
        isMain: true,
        onAction: _signIn,
      );
    }
    if (_missing == _Missing.premium) {
      return _Instead(
        icon: LucideIcons.calendarPlus,
        title: 'Hosting events comes with a premium account',
        body:
            'You can still browse events and say which ones you’re attending.',
        action: 'See all events',
        onAction: toList,
      );
    }
    if (_missing == _Missing.event) {
      return _Instead(
        icon: LucideIcons.calendarX2,
        title: 'This event isn’t available',
        body: 'It may have been removed, or the link may be wrong.',
        action: 'See all events',
        onAction: toList,
      );
    }
    if (error != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Trouble(
          icon: null,
          title: 'The form didn’t load',
          lines: [eventErrorText(error)],
          action: 'Try again',
          onAction: _load,
        ),
      );
    }
    return const Center(
      child: CircularProgressIndicator(semanticsLabel: 'Loading the form'),
    );
  }
}

class _Instead extends StatelessWidget {
  const _Instead({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    required this.onAction,
    this.isMain = false,
  });

  final IconData icon;
  final String title;
  final String body;
  final String action;
  final VoidCallback onAction;
  final bool isMain;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        children: [
          Semantics(
            container: true,
            liveRegion: true,
            child: ForumEmptyState(icon: icon, title: title, body: body),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: ClayButton(
              label: action,
              variant: isMain
                  ? ClayButtonVariant.primary
                  : ClayButtonVariant.outline,
              size: ClayButtonSize.medium,
              wrap: true,
              onPressed: onAction,
            ),
          ),
        ],
      ),
    ),
  );
}
