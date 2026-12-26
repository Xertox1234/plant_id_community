import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/clay_button.dart';
import '../providers/event_forms.dart';
import '../services/event_photos.dart';
import 'event_cover.dart';
import 'form_fields.dart' show FormError;

/// The event form's photo: chosen, looked at and taken off again. It is sent
/// once the event is saved.
class FormPhoto extends StatelessWidget {
  const FormPhoto({super.key, required this.model});

  final EventFormModel model;

  @override
  Widget build(BuildContext context) {
    final photo = model.photo;
    final saved = model.event?.coverUrl;
    final isOff = model.isPicking || model.isSending;
    Widget button(String label, VoidCallback onTap, {bool isQuiet = false}) =>
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: ClayButton(
            label: label,
            variant: isQuiet
                ? ClayButtonVariant.ghost
                : ClayButtonVariant.secondary,
            size: ClayButtonSize.medium,
            wrap: true,
            onPressed: isOff ? null : onTap,
          ),
        );
    Widget keepOld() =>
        button('Keep the old photo', () => model.setPhoto(null), isQuiet: true);
    final path = photo?.path;
    final isShown = path != null || saved != null && photo == null;
    final problem = model.photoProblem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isShown) ...[
          if (path != null)
            _Picked(path: path, onBad: () => model.refusePhoto(photo!))
          else
            EventCover(
              url: saved,
              categorySlug: model.form.category,
              height: _height,
              radius: AppSpacing.rLg,
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              button('Change photo', model.pickPhoto),
              if (path != null && saved != null)
                keepOld()
              else
                button(
                  'Remove',
                  () => model.setPhoto(
                    path == null ? const PhotoChange.remove() : null,
                  ),
                  isQuiet: true,
                ),
            ],
          ),
        ] else
          _Empty(
            isBusy: model.isPicking,
            onTap: isOff ? null : model.pickPhoto,
          ),
        if (photo != null && photo.isRemoval) ...[
          const SizedBox(height: 10),
          Align(alignment: AlignmentDirectional.centerStart, child: keepOld()),
        ],
        if (problem != null)
          Semantics(liveRegion: true, child: FormError(problem)),
      ],
    );
  }
}

const _height = 193.0;

/// A photo not sent yet. Decorative, like the event's own.
class _Picked extends StatelessWidget {
  const _Picked({required this.path, required this.onBad});

  final String path;
  final VoidCallback onBad;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(AppSpacing.rLg),
      child: ColoredBox(
        color: context.canopy.surface3,
        child: Image.file(
          File(path),
          key: ValueKey(path),
          height: _height,
          width: double.infinity,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) {
            WidgetsBinding.instance.addPostFrameCallback((_) => onBad());
            return const SizedBox(height: _height, width: double.infinity);
          },
        ),
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.isBusy, required this.onTap});

  final bool isBusy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final radius = BorderRadius.circular(AppSpacing.rLg);
    return Semantics(
      container: true,
      button: true,
      enabled: onTap != null,
      label: 'Add a photo',
      hint: 'Optional',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: canopy.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: canopy.line2),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 150),
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (isBusy)
                  const SizedBox.square(
                    dimension: 28,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(LucideIcons.imagePlus, size: 28, color: canopy.ink2),
                const SizedBox(height: 8),
                Text(
                  'Add a photo',
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyLg.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  'Optional',
                  style: AppTypography.bodySm.copyWith(color: canopy.ink2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
