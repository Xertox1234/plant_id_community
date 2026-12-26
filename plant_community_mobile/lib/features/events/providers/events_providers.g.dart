// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'events_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The list's filters and the form's choices, for [viewer].

@ProviderFor(eventOptions)
final eventOptionsProvider = EventOptionsFamily._();

/// The list's filters and the form's choices, for [viewer].

final class EventOptionsProvider
    extends
        $FunctionalProvider<
          AsyncValue<EventOptions>,
          EventOptions,
          FutureOr<EventOptions>
        >
    with $FutureModifier<EventOptions>, $FutureProvider<EventOptions> {
  /// The list's filters and the form's choices, for [viewer].
  EventOptionsProvider._({
    required EventOptionsFamily super.from,
    required String? super.argument,
  }) : super(
         retry: eventsRetry,
         name: r'eventOptionsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$eventOptionsHash();

  @override
  String toString() {
    return r'eventOptionsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $FutureProviderElement<EventOptions> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<EventOptions> create(Ref ref) {
    final argument = this.argument as String?;
    return eventOptions(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is EventOptionsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$eventOptionsHash() => r'3f4b7897d502a18ad1e62837aabe8ecc0a040b01';

/// The list's filters and the form's choices, for [viewer].

final class EventOptionsFamily extends $Family
    with $FunctionalFamilyOverride<FutureOr<EventOptions>, String?> {
  EventOptionsFamily._()
    : super(
        retry: eventsRetry,
        name: r'eventOptionsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The list's filters and the form's choices, for [viewer].

  EventOptionsProvider call(String? viewer) =>
      EventOptionsProvider._(argument: viewer, from: this);

  @override
  String toString() => r'eventOptionsProvider';
}

/// The changes the viewer has made or met, in order. Its state is the time of
/// the last one.
///
/// A provider that shows events listens to it, and is told of each change as it
/// is made, also while no visible screen watches it. An entry is dropped only
/// once a newer one [_covers] it, which breaks no reader, however old its mark:
/// what is left is a few entries at most for each date the viewer has touched.

@ProviderFor(EventChanges)
final eventChangesProvider = EventChangesProvider._();

/// The changes the viewer has made or met, in order. Its state is the time of
/// the last one.
///
/// A provider that shows events listens to it, and is told of each change as it
/// is made, also while no visible screen watches it. An entry is dropped only
/// once a newer one [_covers] it, which breaks no reader, however old its mark:
/// what is left is a few entries at most for each date the viewer has touched.
final class EventChangesProvider extends $NotifierProvider<EventChanges, int> {
  /// The changes the viewer has made or met, in order. Its state is the time of
  /// the last one.
  ///
  /// A provider that shows events listens to it, and is told of each change as it
  /// is made, also while no visible screen watches it. An entry is dropped only
  /// once a newer one [_covers] it, which breaks no reader, however old its mark:
  /// what is left is a few entries at most for each date the viewer has touched.
  EventChangesProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'eventChangesProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$eventChangesHash();

  @$internal
  @override
  EventChanges create() => EventChanges();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(int value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<int>(value),
    );
  }
}

String _$eventChangesHash() => r'9c95671a4bd98515ad2eebc39fc69ffee79bc273';

/// The changes the viewer has made or met, in order. Its state is the time of
/// the last one.
///
/// A provider that shows events listens to it, and is told of each change as it
/// is made, also while no visible screen watches it. An entry is dropped only
/// once a newer one [_covers] it, which breaks no reader, however old its mark:
/// what is left is a few entries at most for each date the viewer has touched.

abstract class _$EventChanges extends $Notifier<int> {
  int build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<int, int>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<int, int>,
              int,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// What the list is filtered by. Kept while the app runs, so that it is there
/// again after leaving the tab. Signing in keeps them, but for the personal one;
/// signing out, or another account, starts with none.

@ProviderFor(EventsFilter)
final eventsFilterProvider = EventsFilterProvider._();

/// What the list is filtered by. Kept while the app runs, so that it is there
/// again after leaving the tab. Signing in keeps them, but for the personal one;
/// signing out, or another account, starts with none.
final class EventsFilterProvider
    extends $NotifierProvider<EventsFilter, EventFilters> {
  /// What the list is filtered by. Kept while the app runs, so that it is there
  /// again after leaving the tab. Signing in keeps them, but for the personal one;
  /// signing out, or another account, starts with none.
  EventsFilterProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'eventsFilterProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$eventsFilterHash();

  @$internal
  @override
  EventsFilter create() => EventsFilter();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(EventFilters value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<EventFilters>(value),
    );
  }
}

String _$eventsFilterHash() => r'f568de50f1d0f0bedf94db631cd7e7d5651e12b7';

/// What the list is filtered by. Kept while the app runs, so that it is there
/// again after leaving the tab. Signing in keeps them, but for the personal one;
/// signing out, or another account, starts with none.

abstract class _$EventsFilter extends $Notifier<EventFilters> {
  EventFilters build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<EventFilters, EventFilters>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<EventFilters, EventFilters>,
              EventFilters,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The dates that match [filters]. A reply changes its row in place, also where
/// the row no longer matches: it goes with the next refresh. A date that a reply
/// brings under Attending comes when the list [catchUp]s, and so does what a
/// block or an unblock of a host changes.

@ProviderFor(EventsList)
final eventsListProvider = EventsListFamily._();

/// The dates that match [filters]. A reply changes its row in place, also where
/// the row no longer matches: it goes with the next refresh. A date that a reply
/// brings under Attending comes when the list [catchUp]s, and so does what a
/// block or an unblock of a host changes.
final class EventsListProvider
    extends $AsyncNotifierProvider<EventsList, PagedList<DateCard>> {
  /// The dates that match [filters]. A reply changes its row in place, also where
  /// the row no longer matches: it goes with the next refresh. A date that a reply
  /// brings under Attending comes when the list [catchUp]s, and so does what a
  /// block or an unblock of a host changes.
  EventsListProvider._({
    required EventsListFamily super.from,
    required (EventFilters, String?) super.argument,
  }) : super(
         retry: eventsRetry,
         name: r'eventsListProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$eventsListHash();

  @override
  String toString() {
    return r'eventsListProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  EventsList create() => EventsList();

  @override
  bool operator ==(Object other) {
    return other is EventsListProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$eventsListHash() => r'e494073af275289e5e33c4b3e08b5eac0d2bfd8d';

/// The dates that match [filters]. A reply changes its row in place, also where
/// the row no longer matches: it goes with the next refresh. A date that a reply
/// brings under Attending comes when the list [catchUp]s, and so does what a
/// block or an unblock of a host changes.

final class EventsListFamily extends $Family
    with
        $ClassFamilyOverride<
          EventsList,
          AsyncValue<PagedList<DateCard>>,
          PagedList<DateCard>,
          FutureOr<PagedList<DateCard>>,
          (EventFilters, String?)
        > {
  EventsListFamily._()
    : super(
        retry: eventsRetry,
        name: r'eventsListProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The dates that match [filters]. A reply changes its row in place, also where
  /// the row no longer matches: it goes with the next refresh. A date that a reply
  /// brings under Attending comes when the list [catchUp]s, and so does what a
  /// block or an unblock of a host changes.

  EventsListProvider call(EventFilters filters, String? viewer) =>
      EventsListProvider._(argument: (filters, viewer), from: this);

  @override
  String toString() => r'eventsListProvider';
}

/// The dates that match [filters]. A reply changes its row in place, also where
/// the row no longer matches: it goes with the next refresh. A date that a reply
/// brings under Attending comes when the list [catchUp]s, and so does what a
/// block or an unblock of a host changes.

abstract class _$EventsList extends $AsyncNotifier<PagedList<DateCard>> {
  late final _$args = ref.$arg as (EventFilters, String?);
  EventFilters get filters => _$args.$1;
  String? get viewer => _$args.$2;

  FutureOr<PagedList<DateCard>> build(EventFilters filters, String? viewer);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<AsyncValue<PagedList<DateCard>>, PagedList<DateCard>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<PagedList<DateCard>>, PagedList<DateCard>>,
              AsyncValue<PagedList<DateCard>>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args.$1, _$args.$2));
  }
}

/// The soonest event anywhere, for the forum: the first row of the upcoming
/// list. Null when nothing is coming up. A change that can make it another one
/// has it asked for again; what is on screen stays meanwhile, and if that fails.

@ProviderFor(NextEvent)
final nextEventProvider = NextEventFamily._();

/// The soonest event anywhere, for the forum: the first row of the upcoming
/// list. Null when nothing is coming up. A change that can make it another one
/// has it asked for again; what is on screen stays meanwhile, and if that fails.
final class NextEventProvider
    extends $AsyncNotifierProvider<NextEvent, DateCard?> {
  /// The soonest event anywhere, for the forum: the first row of the upcoming
  /// list. Null when nothing is coming up. A change that can make it another one
  /// has it asked for again; what is on screen stays meanwhile, and if that fails.
  NextEventProvider._({
    required NextEventFamily super.from,
    required String? super.argument,
  }) : super(
         retry: eventsRetry,
         name: r'nextEventProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$nextEventHash();

  @override
  String toString() {
    return r'nextEventProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  NextEvent create() => NextEvent();

  @override
  bool operator ==(Object other) {
    return other is NextEventProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$nextEventHash() => r'c1c186c07e3b0b05b0075fd336c1d536c06ba79e';

/// The soonest event anywhere, for the forum: the first row of the upcoming
/// list. Null when nothing is coming up. A change that can make it another one
/// has it asked for again; what is on screen stays meanwhile, and if that fails.

final class NextEventFamily extends $Family
    with
        $ClassFamilyOverride<
          NextEvent,
          AsyncValue<DateCard?>,
          DateCard?,
          FutureOr<DateCard?>,
          String?
        > {
  NextEventFamily._()
    : super(
        retry: eventsRetry,
        name: r'nextEventProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The soonest event anywhere, for the forum: the first row of the upcoming
  /// list. Null when nothing is coming up. A change that can make it another one
  /// has it asked for again; what is on screen stays meanwhile, and if that fails.

  NextEventProvider call(String? viewer) =>
      NextEventProvider._(argument: viewer, from: this);

  @override
  String toString() => r'nextEventProvider';
}

/// The soonest event anywhere, for the forum: the first row of the upcoming
/// list. Null when nothing is coming up. A change that can make it another one
/// has it asked for again; what is on screen stays meanwhile, and if that fails.

abstract class _$NextEvent extends $AsyncNotifier<DateCard?> {
  late final _$args = ref.$arg as String?;
  String? get viewer => _$args;

  FutureOr<DateCard?> build(String? viewer);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<DateCard?>, DateCard?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<DateCard?>, DateCard?>,
              AsyncValue<DateCard?>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}

/// Who is attending one date, for a signed-in [viewer]. Read again when the
/// viewer's reply to it changes, or the viewer blocks or unblocks a member.

@ProviderFor(EventAttendees)
final eventAttendeesProvider = EventAttendeesFamily._();

/// Who is attending one date, for a signed-in [viewer]. Read again when the
/// viewer's reply to it changes, or the viewer blocks or unblocks a member.
final class EventAttendeesProvider
    extends $AsyncNotifierProvider<EventAttendees, PagedList<MemberCard>> {
  /// Who is attending one date, for a signed-in [viewer]. Read again when the
  /// viewer's reply to it changes, or the viewer blocks or unblocks a member.
  EventAttendeesProvider._({
    required EventAttendeesFamily super.from,
    required (String, String, String?) super.argument,
  }) : super(
         retry: eventsRetry,
         name: r'eventAttendeesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$eventAttendeesHash();

  @override
  String toString() {
    return r'eventAttendeesProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  EventAttendees create() => EventAttendees();

  @override
  bool operator ==(Object other) {
    return other is EventAttendeesProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$eventAttendeesHash() => r'81aa4be8510e82a78b424254f9ec1f7e4f654115';

/// Who is attending one date, for a signed-in [viewer]. Read again when the
/// viewer's reply to it changes, or the viewer blocks or unblocks a member.

final class EventAttendeesFamily extends $Family
    with
        $ClassFamilyOverride<
          EventAttendees,
          AsyncValue<PagedList<MemberCard>>,
          PagedList<MemberCard>,
          FutureOr<PagedList<MemberCard>>,
          (String, String, String?)
        > {
  EventAttendeesFamily._()
    : super(
        retry: eventsRetry,
        name: r'eventAttendeesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Who is attending one date, for a signed-in [viewer]. Read again when the
  /// viewer's reply to it changes, or the viewer blocks or unblocks a member.

  EventAttendeesProvider call(String slug, String date, String? viewer) =>
      EventAttendeesProvider._(argument: (slug, date, viewer), from: this);

  @override
  String toString() => r'eventAttendeesProvider';
}

/// Who is attending one date, for a signed-in [viewer]. Read again when the
/// viewer's reply to it changes, or the viewer blocks or unblocks a member.

abstract class _$EventAttendees extends $AsyncNotifier<PagedList<MemberCard>> {
  late final _$args = ref.$arg as (String, String, String?);
  String get slug => _$args.$1;
  String get date => _$args.$2;
  String? get viewer => _$args.$3;

  FutureOr<PagedList<MemberCard>> build(
    String slug,
    String date,
    String? viewer,
  );
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<AsyncValue<PagedList<MemberCard>>, PagedList<MemberCard>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                AsyncValue<PagedList<MemberCard>>,
                PagedList<MemberCard>
              >,
              AsyncValue<PagedList<MemberCard>>,
              Object?,
              Object?
            >;
    return element.handleCreate(
      ref,
      () => build(_$args.$1, _$args.$2, _$args.$3),
    );
  }
}

/// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
/// screen is the screen's to know, so that another one shows without loading.
///
/// An event that is gone is an error of kind [FailureKind.gone], also when it
/// goes while on screen. Riverpod keeps the last value beside an error, so look
/// at the error first.

@ProviderFor(EventDetailNotifier)
final eventDetailProvider = EventDetailNotifierFamily._();

/// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
/// screen is the screen's to know, so that another one shows without loading.
///
/// An event that is gone is an error of kind [FailureKind.gone], also when it
/// goes while on screen. Riverpod keeps the last value beside an error, so look
/// at the error first.
final class EventDetailNotifierProvider
    extends $AsyncNotifierProvider<EventDetailNotifier, EventDetail> {
  /// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
  /// screen is the screen's to know, so that another one shows without loading.
  ///
  /// An event that is gone is an error of kind [FailureKind.gone], also when it
  /// goes while on screen. Riverpod keeps the last value beside an error, so look
  /// at the error first.
  EventDetailNotifierProvider._({
    required EventDetailNotifierFamily super.from,
    required (String, String?) super.argument,
  }) : super(
         retry: eventsRetry,
         name: r'eventDetailProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$eventDetailNotifierHash();

  @override
  String toString() {
    return r'eventDetailProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  EventDetailNotifier create() => EventDetailNotifier();

  @override
  bool operator ==(Object other) {
    return other is EventDetailNotifierProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$eventDetailNotifierHash() =>
    r'a0d05f74da353a5befac23a16bb0f0cde38fbe78';

/// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
/// screen is the screen's to know, so that another one shows without loading.
///
/// An event that is gone is an error of kind [FailureKind.gone], also when it
/// goes while on screen. Riverpod keeps the last value beside an error, so look
/// at the error first.

final class EventDetailNotifierFamily extends $Family
    with
        $ClassFamilyOverride<
          EventDetailNotifier,
          AsyncValue<EventDetail>,
          EventDetail,
          FutureOr<EventDetail>,
          (String, String?)
        > {
  EventDetailNotifierFamily._()
    : super(
        retry: eventsRetry,
        name: r'eventDetailProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
  /// screen is the screen's to know, so that another one shows without loading.
  ///
  /// An event that is gone is an error of kind [FailureKind.gone], also when it
  /// goes while on screen. Riverpod keeps the last value beside an error, so look
  /// at the error first.

  EventDetailNotifierProvider call(String slug, String? viewer) =>
      EventDetailNotifierProvider._(argument: (slug, viewer), from: this);

  @override
  String toString() => r'eventDetailProvider';
}

/// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
/// screen is the screen's to know, so that another one shows without loading.
///
/// An event that is gone is an error of kind [FailureKind.gone], also when it
/// goes while on screen. Riverpod keeps the last value beside an error, so look
/// at the error first.

abstract class _$EventDetailNotifier extends $AsyncNotifier<EventDetail> {
  late final _$args = ref.$arg as (String, String?);
  String get slug => _$args.$1;
  String? get viewer => _$args.$2;

  FutureOr<EventDetail> build(String slug, String? viewer);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<EventDetail>, EventDetail>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<EventDetail>, EventDetail>,
              AsyncValue<EventDetail>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args.$1, _$args.$2));
  }
}

/// [viewer]'s replies to an event's dates, for its page and for its card in a
/// thread. A reply shows at once, for its own date only, and goes back with a
/// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.

@ProviderFor(EventReplies)
final eventRepliesProvider = EventRepliesFamily._();

/// [viewer]'s replies to an event's dates, for its page and for its card in a
/// thread. A reply shows at once, for its own date only, and goes back with a
/// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.
final class EventRepliesProvider
    extends $NotifierProvider<EventReplies, EventRepliesState> {
  /// [viewer]'s replies to an event's dates, for its page and for its card in a
  /// thread. A reply shows at once, for its own date only, and goes back with a
  /// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.
  EventRepliesProvider._({
    required EventRepliesFamily super.from,
    required (String, String?) super.argument,
  }) : super(
         retry: null,
         name: r'eventRepliesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$eventRepliesHash();

  @override
  String toString() {
    return r'eventRepliesProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  EventReplies create() => EventReplies();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(EventRepliesState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<EventRepliesState>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is EventRepliesProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$eventRepliesHash() => r'1351234bed0649e325b14b2b569b0eac2b76c732';

/// [viewer]'s replies to an event's dates, for its page and for its card in a
/// thread. A reply shows at once, for its own date only, and goes back with a
/// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.

final class EventRepliesFamily extends $Family
    with
        $ClassFamilyOverride<
          EventReplies,
          EventRepliesState,
          EventRepliesState,
          EventRepliesState,
          (String, String?)
        > {
  EventRepliesFamily._()
    : super(
        retry: null,
        name: r'eventRepliesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// [viewer]'s replies to an event's dates, for its page and for its card in a
  /// thread. A reply shows at once, for its own date only, and goes back with a
  /// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.

  EventRepliesProvider call(String slug, String? viewer) =>
      EventRepliesProvider._(argument: (slug, viewer), from: this);

  @override
  String toString() => r'eventRepliesProvider';
}

/// [viewer]'s replies to an event's dates, for its page and for its card in a
/// thread. A reply shows at once, for its own date only, and goes back with a
/// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.

abstract class _$EventReplies extends $Notifier<EventRepliesState> {
  late final _$args = ref.$arg as (String, String?);
  String get slug => _$args.$1;
  String? get viewer => _$args.$2;

  EventRepliesState build(String slug, String? viewer);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<EventRepliesState, EventRepliesState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<EventRepliesState, EventRepliesState>,
              EventRepliesState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args.$1, _$args.$2));
  }
}
