import 'package:flutter/material.dart';

import '../../forum/widgets/forum_style.dart';
import '../providers/event_forms.dart';
import '../utils/event_form.dart';
import 'event_parts.dart';
import 'form_fields.dart';
import 'form_schedule.dart' show pickFrom;

/// The event form's "Where": a venue, or a link to join.
class FormPlace extends StatelessWidget {
  const FormPlace({super.key, required this.model, required this.anchors});

  final EventFormModel model;
  final FormAnchors anchors;

  @override
  Widget build(BuildContext context) {
    final form = model.form;
    final isHere = form.place == EventPlace.inPerson;
    final hasLink = !isHere || form.alsoOnline;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const ForumSectionHeader('Where'),
        Two(
          first: 'In person',
          second: 'Online',
          isFirst: isHere,
          onChanged: (isHere) => model.change(
            'place',
            model.form.copyWith(
              place: isHere ? EventPlace.inPerson : EventPlace.online,
            ),
          ),
        ),
        const SizedBox(height: 20),
        if (isHere) ..._venue(context),
        if (isHere && hasLink) const SizedBox(height: 18),
        if (hasLink)
          FormWords(
            key: const ValueKey('online_url'),
            label: 'Link to join',
            hint: 'https://',
            help: 'Anyone who opens the event can see this link.',
            value: form.onlineUrl,
            keyboard: TextInputType.url,
            capitals: TextCapitalization.none,
            error: model.errors['online_url'],
            enabled: !model.isSending,
            focusNode: anchors.nodeOf('online_url'),
            onChanged: (text) => model.change(
              'online_url',
              model.form.copyWith(onlineUrl: text),
            ),
          ),
      ],
    );
  }

  List<Widget> _venue(BuildContext context) {
    final form = model.form;
    final errors = model.errors;
    final countries = model.options.countries;
    final country = countries.where((c) => c.code == form.country).firstOrNull;
    final regions = country?.regions ?? const [];
    final isOpen = !model.isSending;
    return [
      FormWords(
        key: const ValueKey('venue_name'),
        label: 'Venue',
        value: form.venueName,
        max: 120,
        capitals: TextCapitalization.words,
        error: errors['venue_name'],
        enabled: isOpen,
        focusNode: anchors.nodeOf('venue_name'),
        onChanged: (text) =>
            model.change('venue_name', model.form.copyWith(venueName: text)),
      ),
      const SizedBox(height: 18),
      FormWords(
        key: const ValueKey('address'),
        label: 'Street address',
        help: 'This is public. Use a venue address, not your home.',
        value: form.address,
        max: 200,
        capitals: TextCapitalization.words,
        error: errors['address'],
        enabled: isOpen,
        focusNode: anchors.nodeOf('address'),
        onChanged: (text) =>
            model.change('address', model.form.copyWith(address: text)),
      ),
      const SizedBox(height: 18),
      FormWords(
        key: const ValueKey('city'),
        label: 'City',
        value: form.city,
        max: 80,
        capitals: TextCapitalization.words,
        error: errors['city'],
        enabled: isOpen,
        focusNode: anchors.nodeOf('city'),
        onChanged: (text) =>
            model.change('city', model.form.copyWith(city: text)),
      ),
      const SizedBox(height: 18),
      Pair(
        need: 320,
        gapWidth: 10,
        gapHeight: 18,
        first: FormPick(
          label: 'Province or state',
          value:
              regions.where((r) => r.code == form.region).firstOrNull?.name ??
              form.region,
          hint: country == null ? 'Pick a country first' : 'Pick one',
          error: errors['region'],
          focusNode: anchors.nodeOf('region'),
          onTap: isOpen && country != null
              ? () async {
                  final picked = await pickFrom<String>(
                    context,
                    title: 'Province or state',
                    selected: form.region,
                    groups: [
                      (null, [for (final r in regions) (r.code, r.name)]),
                    ],
                  );
                  if (picked == null) return;
                  model.change('region', model.form.copyWith(region: picked));
                }
              : null,
        ),
        second: FormPick(
          label: 'Country',
          value: country?.name ?? form.country,
          hint: 'Pick one',
          error: errors['country'],
          focusNode: anchors.nodeOf('country'),
          onTap: isOpen
              ? () async {
                  final picked = await pickFrom<String>(
                    context,
                    title: 'Country',
                    selected: form.country,
                    groups: [
                      (null, [for (final c in countries) (c.code, c.name)]),
                    ],
                  );
                  if (picked == null || picked == model.form.country) return;
                  model.change(
                    'country',
                    model.form.copyWith(country: picked, region: ''),
                  );
                }
              : null,
        ),
      ),
    ];
  }
}
