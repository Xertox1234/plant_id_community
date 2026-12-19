import 'package:flutter/material.dart';

// A stand-in so the Care list route exists from slice 3's Task 3 on. Task 6
// replaces [CareListPlaceholderScreen] with the Care list; this file goes
// then.

/// `/my-plants/care` until the Care list lands.
class CareListPlaceholderScreen extends StatelessWidget {
  const CareListPlaceholderScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: const BackButton(), title: const Text('Care')),
    body: const SizedBox.shrink(),
  );
}
