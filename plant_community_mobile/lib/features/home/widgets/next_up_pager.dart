import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/data/my_plants_view.dart';
import '../home_motion.dart';
import '../home_today.dart';
import 'next_up_card.dart';

/// Home's hero on a day with nothing due: one card per plant with care
/// coming, soonest first, swiped sideways. A plant whose care was logged
/// early from here keeps its place and says so ("Watered") until Undo or
/// until Home is rebuilt, though its next care has moved weeks away. A log
/// the server refuses lets the card go, so the care is offered again.
class NextUpPager extends ConsumerStatefulWidget {
  const NextUpPager({super.key, required this.items, required this.now});

  /// Each plant's next care, soonest first ([homeUpNext]).
  final List<DueCare> items;
  final DateTime now;

  static const dotsKey = Key('home-next-dots');

  @override
  ConsumerState<NextUpPager> createState() => _NextUpPagerState();
}

class _NextUpPagerState extends ConsumerState<NextUpPager> {
  final _controller = ScrollController();
  // Plant uuids in the order first shown, so a logged card does not jump.
  final _order = <String>[];
  // The card as it was when its care was logged from here, by plant uuid.
  final _logged = <String, DueCare>{};
  // The outbox action id of each of those logs, by plant uuid.
  final _actions = <String, String>{};
  int _page = 0;
  double _pageWidth = 1;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onScroll);
  }

  void _onScroll() {
    final page = (_controller.offset / _pageWidth).round();
    if (page != _page) setState(() => _page = page);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(myPlantsViewProvider.select((v) => v.rejections), (_, next) {
      final refused = {for (final n in next) n.actionId};
      final gone = [
        for (final e in _actions.entries)
          if (refused.contains(e.value)) e.key,
      ];
      if (gone.isEmpty) return;
      setState(() {
        for (final id in gone) {
          _logged.remove(id);
          _actions.remove(id);
        }
      });
    });
    final byPlant = {for (final d in widget.items) d.plant.uuid: d, ..._logged};
    for (final id in byPlant.keys) {
      if (!_order.contains(id)) _order.add(id);
    }
    final cards = [for (final id in _order) ?byPlant[id]];
    if (cards.isEmpty) return const SizedBox.shrink();

    Widget card(int i) {
      final d = cards[i];
      final id = d.plant.uuid;
      return NextUpCard(
        next: d,
        now: widget.now,
        first: i == 0,
        logged: _logged.containsKey(id),
        onLog: (action) => setState(() {
          _logged[id] = d;
          _actions[id] = action;
        }),
        onUndo: () {
          if (!mounted) return;
          setState(() {
            _logged.remove(id);
            _actions.remove(id);
          });
        },
      );
    }

    if (cards.length == 1) return card(0);
    return LayoutBuilder(
      builder: (context, box) {
        _pageWidth = box.maxWidth;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SingleChildScrollView(
              controller: _controller,
              scrollDirection: Axis.horizontal,
              physics: const PageScrollPhysics(),
              // Unclipped: a clip cut each card's shadow into a grey block,
              // and it lets the next card show in the page's margin as
              // the cue to swipe.
              clipBehavior: Clip.none,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < cards.length; i++)
                    SizedBox(
                      width: box.maxWidth,
                      // A page is the viewport wide; its card stops short,
                      // so there is a gap before the next card's edge.
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: card(i),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _Dots(count: cards.length, active: _page),
          ],
        );
      },
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.active});

  final int count;
  final int active;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final still = MediaQuery.disableAnimationsOf(context);
    return ExcludeSemantics(
      child: Row(
        key: NextUpPager.dotsKey,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: still ? Duration.zero : homeFade,
              curve: homeCurve,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == active ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == active ? cs.primary : ext.line2,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}
