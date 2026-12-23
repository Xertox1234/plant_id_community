"""Event cover photos.

The checks are the four layers of
``backend/docs/patterns/security/file-upload.md`` (extension, content type,
size, Pillow), copied from the forum package rather than imported. Unlike
there, every accepted file is rebuilt from its pixels, so nothing a camera or
an editor wrote into it, a location above all, is ever stored or served. It is
also stored no larger than ``MAX_SIDE``.
"""

import io
import logging
import uuid

from django.contrib.auth.base_user import AbstractBaseUser
from django.core.files.uploadedfile import SimpleUploadedFile, UploadedFile
from django.db import transaction
from django.db.models import ForeignObjectRel
from PIL import Image, ImageCms, ImageMath, ImageOps
from wagtail.images import get_image_model
from wagtail.images.models import AbstractImage
from wagtail.models import Collection, ReferenceIndex

from .conf import get_setting
from .inputs import EventError
from .models import Event
from .services import lock_live_event

logger = logging.getLogger("wagtail_events")

# The one size covers are shown at. Originals are never served.
COVER_FILTER = "fill-800x450"
# The only decoders Pillow may try. A phone's multi-frame MPO is opened by the
# JPEG one.
FORMATS = ("JPEG", "PNG", "GIF", "WEBP")
WHITE = (255, 255, 255)
# The long side of what is stored; the rendition is 800 wide.
MAX_SIDE = 2400


def clean_cover(upload: UploadedFile) -> SimpleUploadedFile:
    """``upload`` as it may be stored: an upright sRGB JPEG of its first frame,
    with no metadata, under a random name. Raises ``EventError`` for a file
    that is not an acceptable image."""
    name = upload.name or ""
    extension = name.rsplit(".", 1)[-1].lower() if "." in name else ""
    if extension not in get_setting("IMAGE_ALLOWED_EXTENSIONS"):
        raise _refusal("extension")
    if upload.content_type not in get_setting("IMAGE_ALLOWED_MIME_TYPES"):
        raise _refusal("content type")
    max_size = get_setting("IMAGE_MAX_SIZE_BYTES")
    if upload.size > max_size:
        raise _refusal("file size")

    try:
        upload.seek(0)
        with Image.open(upload, formats=FORMATS) as source:
            # From the header, before any pixel is decoded.
            width, height = source.size
            if (
                width > get_setting("IMAGE_MAX_WIDTH")
                or height > get_setting("IMAGE_MAX_HEIGHT")
                or width * height > get_setting("IMAGE_MAX_PIXELS")
            ):
                raise _refusal("dimensions")
            source.verify()
        upload.seek(0)
        with Image.open(upload, formats=FORMATS) as source:
            # A JPEG can be decoded at a half, quarter or eighth of its size;
            # other formats ignore this.
            source.draft(source.mode, _bounded(source.size))
            source.load()  # verify() does not notice a file cut short.
            # Small first: each later step makes its own copy.
            image = ImageOps.exif_transpose(_shrunk(_with_alpha(source)))
        image = _flattened(image)
        output = io.BytesIO()
        # A new image from the pixels alone carries nothing over.
        clean = Image.frombytes("RGB", image.size, image.tobytes())
        clean.save(output, "JPEG", quality=90)
    except EventError:
        raise
    except Exception as error:
        # Crafted files make Pillow raise almost anything; all of it is a bad
        # file, not a server error.
        raise _refusal(type(error).__name__) from error
    if output.tell() > max_size:
        raise _refusal("rebuilt file size")
    return SimpleUploadedFile(
        f"{uuid.uuid4().hex}.jpg", output.getvalue(), content_type="image/jpeg"
    )


def _refusal(reason: str) -> EventError:
    # The file's name is the member's own and may say something about them.
    logger.warning("[SECURITY] Event cover rejected: %s", reason)
    return EventError("invalid", "image")


def _bounded(size: tuple[int, int]) -> tuple[int, int]:
    """``size`` scaled down to fit ``MAX_SIDE``, never up."""
    scale = min(1, MAX_SIDE / max(size))
    width, height = (max(1, round(side * scale)) for side in size)
    return width, height


def _with_alpha(image: Image.Image) -> Image.Image:
    """``image`` in a mode that can be resized: anything see-through, a
    transparency key or palette entry included, becomes an alpha band. Resizing
    a key or a palette as it stands would blend the clear pixels' colour into
    their neighbours."""
    if image.mode.startswith("I"):
        return _from_16_bit(image)
    if image.mode in ("LA", "RGBA"):
        return image  # convert() would only make a full-size copy.
    if image.has_transparency_data:
        rgba = image.convert("RGBA")
        if image.mode not in ("L", "LA"):
            return rgba
        # Grey stays one channel, so that a grey profile still fits it.
        grey = Image.merge("LA", (rgba.getchannel("R"), rgba.getchannel("A")))
        grey.info = rgba.info  # merge() drops the orientation and profile.
        return grey
    if image.mode not in ("RGB", "L", "CMYK"):
        return image.convert("RGB")
    return image


def _from_16_bit(image: Image.Image) -> Image.Image:
    """16-bit grey, which convert() would clip to white rather than scale."""
    info = dict(image.info)
    key = info.pop("transparency", None)
    grey = image.point(lambda value: value * (1 / 256)).convert("L")
    if key is not None:
        solid = ImageMath.lambda_eval(
            lambda args: args["convert"]((args["value"] != key) * 255, "L"),
            value=image.convert("I"),
        )
        grey = Image.merge("LA", (grey, solid))
    grey.info = info
    return grey


def _shrunk(image: Image.Image) -> Image.Image:
    """``image`` at no more than ``MAX_SIDE``. resize() premultiplies an alpha
    band itself, so clear pixels add no colour to their neighbours."""
    size = _bounded(image.size)
    if size == image.size:
        return image
    return image.resize(size, Image.Resampling.LANCZOS, reducing_gap=3.0)


def _flattened(image: Image.Image) -> Image.Image:
    """``image`` in sRGB, with anything see-through laid on white."""
    icc = image.info.get("icc_profile")
    alpha = None
    if image.mode in ("LA", "RGBA"):
        alpha = image.getchannel("A")
        image = image.getchannel("L") if image.mode == "LA" else image.convert("RGB")
    if icc:
        try:
            converted = ImageCms.profileToProfile(
                image,
                ImageCms.ImageCmsProfile(io.BytesIO(icc)),
                ImageCms.createProfile("sRGB"),
                outputMode="RGB",
            )
            image = converted or image
        except (ImageCms.PyCMSError, OSError, ValueError, TypeError):
            logger.info("[IMAGE] Event cover colour profile not applied")
    image = image.convert("RGB")
    if alpha is None:
        return image
    backdrop = Image.new("RGB", image.size, WHITE)
    backdrop.paste(image, mask=alpha)
    return backdrop


def get_cover_collection() -> Collection:
    """The cover collection, made under the root if absent.

    ``Collection.name`` is not unique, so two first uploads could each make
    one. The usual read takes no lock; only creating locks the root row.
    """
    name = get_setting("IMAGE_COLLECTION_NAME")
    root = Collection.get_first_root_node()
    existing = root.get_children().filter(name=name).first()
    if existing is not None:
        return existing
    with transaction.atomic():
        locked_root = Collection.objects.select_for_update().get(pk=root.pk)
        existing = locked_root.get_children().filter(name=name).first()
        if existing is not None:
            return existing
        return locked_root.add_child(name=name)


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


def replace_cover(
    event: Event, upload: UploadedFile | None, user: AbstractBaseUser
) -> None:
    """Give ``event`` the cover in ``upload``, or none when it is None, and
    delete the image it replaces. Raises ``EventError`` for a bad file or an
    event that is not live. Permission is the caller's to check."""
    image = cleaned = None
    if upload is not None:
        # All the slow work on the file is done before any row is locked, and
        # a refused file leaves nothing behind, not even the collection.
        cleaned = clean_cover(upload)
    collection = get_cover_collection()
    if cleaned is not None:
        image = get_image_model()(
            file=cleaned,
            collection=collection,
            uploaded_by_user=user,
        )
    committed: list[bool] = []
    try:
        with transaction.atomic():
            # First in line, so it has run before any other on_commit callback
            # can raise. Inside an outer transaction none runs in here, and an
            # exception then means this savepoint was rolled back.
            transaction.on_commit(lambda: committed.append(True))
            locked = lock_live_event(event.pk)
            old = locked.cover
            if image is None and old is None:
                return
            if image is not None:
                image.title = locked.title
                image.save()
            locked.cover = image
            locked.save(update_fields=["cover", "updated_at"])
            # An image from the library, or in use anywhere else, is only
            # unlinked.
            if (
                old is not None
                and old.collection_id == collection.pk
                and not _is_used(old)
            ):
                # Wagtail deletes its files, and its renditions', on commit.
                old.delete()
    except Exception:
        # A rollback does not reach the storage. (An outer transaction that
        # rolls back after this returns does leave the new file behind.)
        if not committed and image is not None and image.file._committed:
            image.file.storage.delete(image.file.name)
        raise
    if image is not None:
        _make_rendition(image)


def _make_rendition(image) -> None:
    """Now, so that an ordinary page view does not have to write it."""
    try:
        with transaction.atomic():
            image.get_rendition(COVER_FILTER)
    except Exception:
        logger.exception("[IMAGE] Event cover rendition failed: image %s", image.pk)
