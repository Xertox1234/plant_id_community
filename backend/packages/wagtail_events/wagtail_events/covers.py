"""Where covers are kept, and when one may be deleted. Apart from ``images`` so
that ``services`` can use it: ``images`` imports the services."""

from django.db import transaction
from django.db.models import ForeignObjectRel
from wagtail.images.models import AbstractImage
from wagtail.models import Collection, ReferenceIndex

from .conf import get_setting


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


def delete_unused_cover(image: AbstractImage, *, any_collection: bool = False) -> None:
    """Delete ``image``, which its event has just stopped using. One from the
    library, or in use anywhere else, stays. Call it in the transaction that
    unlinked it: Wagtail deletes its files, and its renditions', on commit.

    ``any_collection`` is for the cover of an event held for a report: the hold
    cleared its uploader, so one that staff have moved would never be found
    again."""
    if not any_collection:
        collection = _find_cover_collection(Collection.get_first_root_node())
        if collection is None or image.collection_id != collection.pk:
            return
    if not _is_used(image):
        image.delete()


def _find_cover_collection(root: Collection) -> Collection | None:
    name = get_setting("IMAGE_COLLECTION_NAME")
    return root.get_children().filter(name=name).first()


def _is_used(image: AbstractImage) -> bool:
    """Whether anything still refers to ``image``. Wagtail's reference index
    knows the images inside pages and snippets, their text included. It does
    not follow a foreign key of any other model, this package's among them, so
    every relation to the image model is asked too. The index is current only
    while its updates run inside ``save()``, as they do by default."""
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
    return False
