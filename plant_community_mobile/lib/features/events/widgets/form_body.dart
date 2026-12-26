import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_notice.dart';
import '../../forum/widgets/forum_style.dart';
import '../providers/event_forms.dart';
import '../utils/event_form.dart';
import '../utils/form_text.dart';
import 'event_parts.dart';
import 'form_fields.dart';
import 'forum_field.dart';
import 'form_photo.dart';
import 'form_place.dart';
import 'form_schedule.dart';

/// Everything there is to fill in.
class FormBody extends StatelessWidget {
  const FormBody({super.key, required this.model, required this.anchors});

  final EventFormModel model;
  final FormAnchors anchors;

  @override
  Widget build(BuildContext context) {
    final form = model.form;
    final errors = model.errors;
    final event = model.event;
    final isOpen = !model.isSending;
    final shown = shownFields(form);
    final categoryError = errors['category'];
    final wrong = [
      if (errors.isNotEmpty) countText(errors.length, isEdit: model.isEdit),
      for (final MapEntry(:key, :value) in errors.entries)
        if (!shown.contains(key)) unshownText(key, value),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wrong.isNotEmpty) ...[
          CanopyNotice(
            tone: CanopyNoticeTone.error,
            message: wrong.join('\n'),
            // Announced when the form was sent.
            liveRegion: false,
          ),
          const SizedBox(height: 16),
        ],
        if (event != null) ...[
          Text(
            editIntro(event, model.lock),
            style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
          ),
          const SizedBox(height: 16),
        ],
        FormPhoto(model: model),
        const SizedBox(height: 24),
        FormWords(
          label: 'Name',
          hint: 'What’s it called?',
          value: form.title,
          max: 120,
          error: errors['title'],
          enabled: isOpen,
          focusNode: anchors.nodeOf('title'),
          onChanged: (text) =>
              model.change('title', model.form.copyWith(title: text)),
        ),
        const SizedBox(height: 18),
        Focus(
          focusNode: anchors.nodeOf('category'),
          skipTraversal: true,
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: 'Category',
            hint: categoryError,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Text(
                    'Category',
                    style: AppTypography.uiLabel.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                // A pill is 40 to look at and 48 to press.
                Wrap(
                  spacing: 8,
                  children: [
                    for (final category in model.options.categories)
                      Pill(
                        label: category.name,
                        on: form.category == category.slug,
                        onTap: isOpen
                            ? () => model.change(
                                'category',
                                form.copyWith(category: category.slug),
                              )
                            : null,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (categoryError != null) FormError(categoryError),
        const SizedBox(height: 14),
        FormSchedule(model: model, anchors: anchors),
        const SizedBox(height: 14),
        FormPlace(model: model, anchors: anchors),
        const SizedBox(height: 14),
        const ForumSectionHeader('Details'),
        const SizedBox(height: 8),
        FormWords(
          label: 'Description',
          hint: 'What will people find there?',
          value: form.description,
          max: 10000,
          lines: 5,
          error: errors['description'],
          enabled: isOpen,
          focusNode: anchors.nodeOf('description'),
          onChanged: (text) => model.change(
            'description',
            model.form.copyWith(description: text),
          ),
        ),
        const SizedBox(height: 18),
        FormWords(
          label: 'Website or store page',
          hint: 'https://',
          help: 'Optional',
          value: form.externalUrl,
          keyboard: TextInputType.url,
          capitals: TextCapitalization.none,
          error: errors['external_url'],
          enabled: isOpen,
          focusNode: anchors.nodeOf('external_url'),
          onChanged: (text) => model.change(
            'external_url',
            model.form.copyWith(externalUrl: text),
          ),
        ),
        if (event == null) FormForum(model: model, anchors: anchors),
      ],
    );
  }
}
