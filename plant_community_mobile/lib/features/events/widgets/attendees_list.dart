import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/clay_button.dart';
import '../providers/events_providers.dart';
import '../utils/load_failure.dart';
import 'event_parts.dart';

/// Who is attending one date: six names, then all that are loaded, then more
/// pages. Give it a key of the date: which names are unfolded is the date's.
class AttendeesList extends ConsumerStatefulWidget {
  const AttendeesList({super.key, required this.provider, required this.count});

  final EventAttendeesProvider provider;

  /// Everyone attending, those hidden from this viewer included.
  final int count;

  @override
  ConsumerState<AttendeesList> createState() => _AttendeesListState();
}

class _AttendeesListState extends ConsumerState<AttendeesList> {
  static const _first = 6;

  bool _isUnfolded = false;
  bool _moreFailed = false;

  /// See [hasFailed].
  StackTrace? _asked;

  void _retry() {
    setState(() => _asked = ref.read(widget.provider).stackTrace);
    // The state tells how it went.
    ref.read(widget.provider.notifier).refresh().ignore();
  }

  Future<void> _loadMore() async {
    setState(() => _moreFailed = false);
    try {
      await ref.read(widget.provider.notifier).loadMore();
    } catch (_) {
      if (mounted) setState(() => _moreFailed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(widget.provider);
    if (hasFailed(list, asked: _asked)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _Says('The names didn’t load.', isNews: true),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: ClayButton(
              label: 'Try again',
              variant: ClayButtonVariant.outline,
              size: ClayButtonSize.medium,
              wrap: true,
              onPressed: _retry,
            ),
          ),
        ],
      );
    }
    final paged = list.value;
    if (paged == null) return const _Loading();

    final people = _isUnfolded ? paged.items : paged.items.take(_first);
    final folded = paged.items.length - people.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (paged.items.isEmpty)
          _Says(
            widget.count == 0
                ? 'No one has said they’re attending yet.'
                : 'No names to show you here.',
          ),
        for (final (i, person) in people.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
            child: _Person(
              face: Face(
                username: person.username,
                avatarUrl: person.avatarUrl,
                size: 28,
              ),
              name: Text(
                person.username,
                style: AppTypography.body.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        if (_moreFailed) ...[
          const SizedBox(height: 10),
          const _Says('The rest didn’t load.', isNews: true),
        ],
        if (folded > 0 || paged.hasMore)
          UnderlinedButton(
            label: paged.isLoadingMore
                ? 'Loading…'
                : _moreFailed && folded == 0
                ? 'Try again'
                : paged.hasMore
                ? 'Show more'
                : 'Show $folded more',
            onTap: paged.isLoadingMore
                ? null
                : folded > 0
                ? () => setState(() => _isUnfolded = true)
                : _loadMore,
          ),
      ],
    );
  }
}

class _Says extends StatelessWidget {
  const _Says(this.text, {this.isNews = false});

  final String text;

  /// Whether it is announced when it appears.
  final bool isNews;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: isNews,
    child: Text(
      text,
      style: AppTypography.body.copyWith(color: context.canopy.ink2),
    ),
  );
}

class _Person extends StatelessWidget {
  const _Person({required this.face, required this.name});

  final Widget face;
  final Widget name;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Row(
      children: [
        face,
        const SizedBox(width: 10),
        Expanded(child: name),
      ],
    ),
  );
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) {
    final fill = context.canopy.surface3;
    Widget block(double width, double height, double radius) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
    return Semantics(
      container: true,
      label: 'Loading who’s attending',
      child: Column(
        spacing: 10,
        children: [
          for (final width in const [96.0, 128.0, 112.0])
            _Person(
              face: block(28, 28, AppSpacing.rXs),
              name: Align(
                alignment: AlignmentDirectional.centerStart,
                child: block(width, 14, AppSpacing.rXs),
              ),
            ),
        ],
      ),
    );
  }
}
