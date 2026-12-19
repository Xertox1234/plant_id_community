import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/my_plants_view.dart';

// Stand-ins so the routes My Plants pushes exist from slice 3's Task 3 on.
// Task 4 replaces [MyPlantPlaceholderScreen] with the expanded plant card
// and Task 6 replaces [CareListPlaceholderScreen] with the Care list; this
// file goes then.

/// `/my-plants/:uuid` until the expanded card lands: the plant's name.
class MyPlantPlaceholderScreen extends ConsumerWidget {
  const MyPlantPlaceholderScreen({super.key, required this.uuid});

  final String uuid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plant = ref.watch(myPlantsViewProvider).plantById(uuid);
    final name = plant?.commonName ?? '';
    return Scaffold(
      appBar: AppBar(leading: const BackButton(), title: Text(name)),
      body: Center(child: Text(plant == null ? 'Plant not found' : name)),
    );
  }
}

/// `/my-plants/care` until the Care list lands.
class CareListPlaceholderScreen extends StatelessWidget {
  const CareListPlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: const BackButton(), title: const Text('Care')),
    body: const SizedBox.shrink(),
  );
}
