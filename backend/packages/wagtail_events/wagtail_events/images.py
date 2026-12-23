"""Event cover photos.

The checks are the four layers of
``backend/docs/patterns/security/file-upload.md`` (extension, content type,
size, Pillow), copied from the forum package rather than imported. Unlike
there, every accepted file is rebuilt from its pixels, so nothing a camera or
an editor wrote into it, a location above all, is ever stored or served.
"""

import io
import logging
import uuid

from django.core.files.uploadedfile import SimpleUploadedFile
from django.db import transaction
from PIL import Image, ImageCms, ImageOps
from wagtail.images import get_image_model
from wagtail.models import Collection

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


def clean_cover(upload) -> SimpleUploadedFile:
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
            source.load()  # verify() does not notice a file cut short.
            image = _flattened(ImageOps.exif_transpose(source))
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


def _flattened(image: Image.Image) -> Image.Image:
    """``image`` in sRGB, with anything see-through laid on white."""
    icc = image.info.get("icc_profile")
    alpha = None
    if image.mode.startswith("I"):
        # 16-bit grey, which convert() would clip to white rather than scale.
        key = image.info.pop("transparency", None)
        if key is not None:
            values = memoryview(image.convert("I").tobytes()).cast("i")
            solid = bytes(0 if value == key else 255 for value in values)
            alpha = Image.frombytes("L", image.size, solid)
        image = image.point(lambda value: value * (1 / 256)).convert("L")
    elif image.has_transparency_data:
        rgba = image.convert("RGBA")
        alpha = rgba.getchannel("A")
        # Grey stays one channel, so that a grey profile still fits it.
        image = (
            rgba.getchannel("R") if image.mode in ("L", "LA") else rgba.convert("RGB")
        )
    if image.mode not in ("RGB", "L", "CMYK"):
        image = image.convert("RGB")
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


def replace_cover(event: Event, upload, user) -> None:
    """Give ``event`` the cover in ``upload``, or none when it is None, and
    delete the image it replaces. Raises ``EventError`` for a bad file or an
    event that is not live. Permission is the caller's to check."""
    image = None
    if upload is not None:
        # All the slow work on the file is done before any row is locked.
        cleaned = clean_cover(upload)
        image = get_image_model()(
            file=cleaned,
            collection=get_cover_collection(),
            uploaded_by_user=user,
        )
    try:
        with transaction.atomic():
            locked = lock_live_event(event.pk)
            old = locked.cover
            if image is None and old is None:
                return
            if image is not None:
                image.title = locked.title
                image.save()
            locked.cover = image
            locked.save(update_fields=["cover", "updated_at"])
            if old is not None:
                # Wagtail deletes its files, and its renditions', on commit.
                old.delete()
    except Exception:
        # A rollback does not reach the storage.
        if image is not None and image.file._committed:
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
