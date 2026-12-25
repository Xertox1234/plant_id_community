import 'package:flutter/material.dart';

import '../../../core/routing/app_router.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../auth/return_address.dart';

/// One event, on [date] (a date's uuid) or on its next one.
class EventScreen extends StatelessWidget {
  const EventScreen({super.key, required this.slug, this.date});

  final String slug;
  final String? date;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Event')),
    body: Center(
      child: ClayButton(
        label: 'Sign in',
        onPressed: () => pushSignIn(context, from: eventPath(slug, date: date)),
      ),
    ),
  );
}
