"""Where covers are kept, and when one may be deleted. Apart from ``images`` so
that ``services`` can use it: ``images`` imports the services."""

import logging

from django.apps import apps
from django.db import DatabaseError, transaction
from django.db.models import ForeignObjectRel, Q
from wagtail.images.models import AbstractImage
from wagtail.models import Collection, DraftStateMixin, ReferenceIndex, Revision

from .conf import get_setting

logger = logging.getLogger("wagtail_events")


def get_cover_collection() -> Collection:
    """The cover collection, made under the root if absent.

    ``Collection.name`` is not unique, so two first uploads could each make
    one. The usual read takes no lock; only creating locks the root row.
    """
    root = Collection.get_first_root_node()
    existing = _find_cover_collection(root)
    if existing is not None:
        return existing
    with transaction.atomic():
        locked_root = Collection.objects.select_for_update().get(pk=root.pk)
        existing = _find_cover_collection(locked_root)
        if existing is not None:
            return existing
        return locked_root.add_child(name=get_setting("IMAGE_COLLECTION_NAME"))


def delete_unused_cover(image: AbstractImage, *, any_collection: bool = False) -> bool:
    """Delete ``image``, which its event has just stopped using. One from the
    library, or in use anywhere else, stays. Call it in the transaction that
    unlinked it: Wagtail deletes its files, and its renditions', on commit.
    Returns whether something else was found to use it: False too for one that
    stays because a draft could not be read.

    ``any_collection`` is for the cover of an event held for a report: the hold
    cleared its uploader, so one that staff have moved would never be found
    again."""
    if not any_collection:
        collection = _find_cover_collection(Collection.get_first_root_node())
        if collection is None or image.collection_id != collection.pk:
            return False
    used = _is_used(image)
    if used is False:
        image.delete()
    return used is True


def _find_cover_collection(root: Collection) -> Collection | None:
    name = get_setting("IMAGE_COLLECTION_NAME")
    return root.get_children().filter(name=name).first()


def _is_used(image: AbstractImage) -> bool | None:
    """Whether anything still refers to ``image``; None when nothing was found
    to, but a draft could not be read.

    Wagtail's reference index knows the images inside pages and snippets, their text included. It does
    not follow a foreign key of any other model, this package's among them, so
    every relation to the image model is asked too. The index is current only
    while its updates run inside ``save()``, as they do by default. Neither
    knows what is only in a draft, so those are read last."""
    if ReferenceIndex.get_references_to(image).exists():
        return True
    # Whose rows belong to the image rather than use it.
    renditions = type(image).get_rendition_model()
    for relation in image._meta.get_fields(include_hidden=True):
        if (
            isinstance(relation, ForeignObjectRel)
            and relation.related_model is not renditions
            and not getattr(relation, "parent_link", False)
            and relation.related_model._base_manager.filter(
                **{relation.field.name: image}
            ).exists()
        ):
            return True
    unread = False
    for pk in _draft_ids():
        uses = _draft_uses(pk, image)
        if uses:
            return True
        unread = unread or uses is None
    return None if unread else False


def _draft_ids() -> list[int]:
    """The revisions that hold what no saved row does: the latest of each page
    and snippet with unpublished changes, and any scheduled to go live."""
    wanted = Q(approved_go_live_at__isnull=False)
    for model in apps.get_models():
        if issubclass(model, DraftStateMixin):
            changed = model._base_manager.filter(has_unpublished_changes=True)
            wanted |= Q(pk__in=changed.values("latest_revision"))
    return list(Revision.objects.filter(wanted).values_list("pk", flat=True))


def _draft_uses(revision_id: int, image: AbstractImage) -> bool | None:
    """Whether that revision refers to ``image``, by Wagtail's own reading of its
    references: the one that fills the reference index. None for one that cannot
    be read. A database error is raised: it has broken the caller's transaction,
    so there is no going on."""
    try:
        target = (ReferenceIndex._get_base_content_type(image).pk, str(image.pk))
        draft = Revision.objects.get(pk=revision_id).as_object()
        references = ReferenceIndex._extract_references_from_object(draft)
        return any(reference[:2] == target for reference in references)
    except DatabaseError:
        raise
    except Exception as error:
        # A worker's time limit is no fault of the draft. Matched by name: the
        # package does not import Celery.
        if type(error).__name__ == "SoftTimeLimitExceeded":
            raise
        # Ids only, and no error: an error tracker would be sent this frame.
        logger.warning(
            "[IMAGE] image %s kept: revision %s could not be read: %s",
            image.pk,
            revision_id,
            type(error).__name__,
        )
        return None
