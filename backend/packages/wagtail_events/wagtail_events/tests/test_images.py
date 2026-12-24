import io
import logging
import uuid
from contextlib import contextmanager
from types import SimpleNamespace

import pytest
from django.contrib.contenttypes.models import ContentType
from django.db import transaction
from django.db.models.signals import post_save
from PIL import Image, ImageCms
from PIL.JpegImagePlugin import JpegImageFile
from wagtail.images import get_image_model
from wagtail.models import Collection, ReferenceIndex
from wagtail_events import images
from wagtail_events.conf import get_setting
from wagtail_events.images import clean_cover, get_cover_collection, replace_cover
from wagtail_events.inputs import EventError
from wagtail_events.models import Event
from wagtail_events.services import cancel_event, remove_event
from wagtail_events.signals import event_changed
from wagtail_events.tests import image_files as files
from wagtail_events.tests.factories import make_event

WHITE = (255, 255, 255)


@pytest.fixture(autouse=True)
def media(settings, local_media):
    """Files stay in a throwaway folder, and renditions out of any cache."""
    settings.CACHES = {
        **settings.CACHES,
        "renditions": {"BACKEND": "django.core.cache.backends.dummy.DummyCache"},
    }
    return local_media


def stored(media):
    return sorted(str(p.relative_to(media)) for p in media.rglob("*") if p.is_file())


def cleaned_image(uploaded):
    result = clean_cover(uploaded)
    return Image.open(io.BytesIO(result.read()))


@pytest.fixture
def jpeg_with_gps():
    return files.phone_jpeg()


def test_cover_from_a_phone_loses_its_gps_data(jpeg_with_gps):
    cleaned = clean_cover(jpeg_with_gps)
    with Image.open(cleaned) as img:
        assert not img.getexif() and "exif" not in img.info


def test_sideways_photo_is_upright(jpeg_with_gps):
    image = cleaned_image(jpeg_with_gps)

    assert image.size == (40, 60)
    assert files.close_to(image.getpixel((20, 5)), files.RED)
    assert files.close_to(image.getpixel((20, 55)), files.BLUE)


def test_no_metadata_or_file_name_survives():
    srgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    uploaded = files.phone_jpeg(
        icc_profile=srgb,
        comment=b"planted comment",
        xmp=b'<x:xmpmeta xmlns:x="adobe:ns:meta/">planted xmp</x:xmpmeta>',
    )
    # An IPTC block, in the Photoshop APP13 segment editors write it to.
    iptc = (
        b"Photoshop 3.0\x008BIM\x04\x04\x00\x00\x00\x00\x00\x0c\x1c\x02x\x00\x07planted"
    )
    segment = b"\xff\xed" + (len(iptc) + 2).to_bytes(2, "big") + iptc
    data = uploaded.read()
    data = data[:2] + segment + data[2:]
    marks = [
        b"Exif",
        b"ns.adobe.com/xap",
        b"planted",
        b"ICC_PROFILE",
        b"Photoshop 3.0",
    ]
    assert [mark for mark in marks if mark not in data] == []

    cleaned = clean_cover(files.upload(data, uploaded.name))
    output = cleaned.read()

    assert [mark for mark in [*marks, b"IMG_2027"] if mark in output] == []
    assert "IMG" not in cleaned.name and cleaned.name.endswith(".jpg")
    assert cleaned.content_type == "image/jpeg"
    assert clean_cover(files.jpeg()).name != clean_cover(files.jpeg()).name


def swapped_profile() -> bytes:
    """sRGB with its red and green colorants exchanged, so that honouring it
    visibly turns red into green."""
    data = bytearray(ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
    count = int.from_bytes(data[128:132], "big")
    entries = {bytes(data[at : at + 4]): at for at in range(132, 132 + count * 12, 12)}
    red, green = entries[b"rXYZ"], entries[b"gXYZ"]
    data[red + 4 : red + 12], data[green + 4 : green + 12] = (
        data[green + 4 : green + 12],
        data[red + 4 : red + 12],
    )
    return bytes(data)


def test_the_embedded_colour_profile_is_honoured():
    image = cleaned_image(files.jpeg(color=(255, 0, 0), icc_profile=swapped_profile()))

    red, green, _blue = image.getpixel((10, 10))
    assert green > 200 and red < 60
    assert "icc_profile" not in image.info


def half_clear(mode, color, clear):
    image = Image.new(mode, (40, 40), color)
    image.paste(clear, (0, 0, 20, 40))
    return image


def palette_png():
    image = Image.new("P", (40, 40), 1)
    image.putpalette([0, 0, 0, 200, 0, 0])
    image.paste(0, (0, 0, 20, 40))
    return files.png(image, transparency=0)


@pytest.mark.parametrize(
    "uploaded",
    [
        lambda: files.png(half_clear("RGBA", (200, 0, 0, 255), (0, 0, 0, 0))),
        lambda: files.png(half_clear("LA", (90, 255), (0, 0))),
        lambda: files.png(half_clear("L", 90, 0), transparency=0),
        lambda: files.png(
            half_clear("RGB", (200, 0, 0), (0, 0, 0)), transparency=(0, 0, 0)
        ),
        lambda: files.png(half_clear("I;16", 30000, 0), transparency=0),
        palette_png,
    ],
    ids=["rgba", "grey-alpha", "grey-key", "rgb-key", "grey16-key", "palette"],
)
def test_transparency_is_flattened_on_white(uploaded):
    image = cleaned_image(uploaded())

    assert image.mode == "RGB"
    assert files.close_to(image.getpixel((5, 20)), WHITE)
    assert not files.close_to(image.getpixel((35, 20)), WHITE)


def test_sixteen_bit_grey_is_not_clipped_to_white():
    image = cleaned_image(files.png(Image.new("I;16", (10, 10), 30000)))

    assert files.close_to(image.getpixel((5, 5)), (117, 117, 117), 3)


def test_print_colours_become_rgb():
    cmyk = Image.new("CMYK", (10, 10), (0, 255, 255, 0))
    image = cleaned_image(files.upload(files.encode(cmyk)))

    assert image.mode == "RGB"
    assert files.close_to(image.getpixel((5, 5)), (255, 0, 0), 40)


@pytest.mark.parametrize(
    "file_format,name,content_type",
    [
        ("GIF", "a.gif", "image/gif"),
        ("WEBP", "a.webp", "image/webp"),
        ("PNG", "a.png", "image/png"),
        ("MPO", "a.jpg", "image/jpeg"),
    ],
)
def test_only_the_first_frame_of_several_is_kept(file_format, name, content_type):
    first = Image.new("RGB", (30, 30), files.RED)
    second = Image.new("RGB", (30, 30), files.BLUE)
    data = files.encode(first, file_format, save_all=True, append_images=[second])
    with Image.open(io.BytesIO(data)) as check:
        assert check.n_frames == 2

    image = cleaned_image(files.upload(data, name, content_type))

    assert image.format == "JPEG" and getattr(image, "n_frames", 1) == 1
    assert files.close_to(image.getpixel((15, 15)), files.RED)


def whole_jpeg():
    return files.encode(files.halves((400, 300)))


BAD_FILES = {
    "truncated": lambda: files.upload(whole_jpeg()[: len(whole_jpeg()) // 2]),
    "empty": lambda: files.upload(b""),
    "text": lambda: files.upload(b"not an image at all"),
    "bmp named jpg": lambda: files.upload(files.encode(files.halves(), "BMP"), "a.jpg"),
    "tiff named png": lambda: files.upload(
        files.encode(files.halves(), "TIFF"), "a.png", "image/png"
    ),
    "wrong extension": lambda: files.upload(whole_jpeg(), "a.php"),
    "no extension": lambda: files.upload(whole_jpeg(), "photo"),
    "wrong content type": lambda: files.upload(whole_jpeg(), "a.jpg", "text/html"),
}


@pytest.mark.parametrize("make", BAD_FILES.values(), ids=BAD_FILES.keys())
def test_bad_files_are_refused(make):
    with pytest.raises(EventError) as refusal:
        clean_cover(make())

    assert (refusal.value.code, refusal.value.field) == ("invalid", "image")


@pytest.mark.parametrize(
    "limit,value",
    [
        ("IMAGE_MAX_SIZE_BYTES", 100),
        ("IMAGE_MAX_PIXELS", 2399),
        ("IMAGE_MAX_WIDTH", 59),
        ("IMAGE_MAX_HEIGHT", 39),
    ],
)
def test_each_limit_is_enforced(settings, limit, value):
    before = Image.MAX_IMAGE_PIXELS
    setattr(settings, f"WAGTAILEVENTS_{limit}", value)

    with pytest.raises(EventError) as refusal:
        clean_cover(files.jpeg())

    assert refusal.value.field == "image"
    assert Image.MAX_IMAGE_PIXELS == before  # Pillow's own limit is left alone.


def test_a_rebuilt_file_over_the_size_limit_is_refused(settings):
    noise = Image.effect_noise((200, 200), 100).convert("RGB")
    data = files.encode(noise, quality=20)
    settings.WAGTAILEVENTS_IMAGE_MAX_SIZE_BYTES = len(data) + 100

    with pytest.raises(EventError):
        clean_cover(files.upload(data))


def test_a_refusal_is_logged_without_the_file_name(caplog):
    with caplog.at_level(logging.WARNING, logger="wagtail_events"):
        with pytest.raises(EventError):
            clean_cover(files.upload(b"junk", "my-address.jpg"))

    assert "[SECURITY]" in caplog.text and "my-address" not in caplog.text


# --- The collection ---------------------------------------------------------


def test_the_collection_is_made_once_under_the_root(db, settings):
    settings.WAGTAILEVENTS_IMAGE_COLLECTION_NAME = "Posters"

    first = get_cover_collection()

    assert get_cover_collection() == first
    assert first.name == "Posters"
    assert first.get_parent() == Collection.get_first_root_node()
    assert Collection.objects.filter(name="Posters").count() == 1


def test_the_locked_recheck_reuses_a_collection_made_meanwhile(db, monkeypatch):
    """The other caller's row appears between the first look and the lock."""
    root = Collection.get_first_root_node()
    made = root.add_child(name="Event covers")
    real = Collection.get_children
    looks = []

    def get_children(node):
        looks.append(node.pk)
        return Collection.objects.none() if len(looks) == 1 else real(node)

    monkeypatch.setattr(Collection, "get_children", get_children)

    assert get_cover_collection() == made
    assert len(looks) == 2


# --- Replacing --------------------------------------------------------------


@pytest.fixture
def event(clock, host):
    return make_event(host)


def test_replace_cover_saves_the_clean_copy_and_its_rendition(event, host, media):
    replace_cover(event, files.phone_jpeg(), host)

    event.refresh_from_db()
    cover = event.cover
    assert cover.uploaded_by_user == host
    assert cover.collection == get_cover_collection()
    assert cover.title == event.title
    assert (cover.width, cover.height) == (40, 60)
    assert "IMG" not in cover.file.name
    assert [r.filter_spec for r in cover.renditions.all()] == ["fill-800x450"]
    assert len(stored(media)) == 2


def test_a_rendition_that_fails_does_not_fail_the_upload(
    event, host, monkeypatch, caplog
):
    def fail(*args, **kwargs):
        raise RuntimeError("no room")

    monkeypatch.setattr(get_image_model(), "get_rendition", fail)

    replace_cover(event, files.jpeg(), host)

    event.refresh_from_db()
    assert event.cover is not None
    assert "rendition" in caplog.text


def test_photo_of_a_cancelled_event_can_change_or_go(event, host, media, sent):
    replace_cover(event, files.jpeg(), host)
    cancel_event(event, actor=host)
    sent.clear()
    event.refresh_from_db()
    old = event.cover

    replace_cover(event, files.jpeg(color=files.BLUE), host)
    event.refresh_from_db()
    assert event.cover not in (None, old)

    replace_cover(event, None, host)
    event.refresh_from_db()
    assert event.cover is None
    assert event.status == Event.CANCELLED
    assert sent == []


def test_a_removed_event_takes_no_cover_and_keeps_no_file(event, host, media):
    event.status = Event.REMOVED
    event.save(update_fields=["status"])

    with pytest.raises(EventError) as refusal:
        replace_cover(event, files.jpeg(), host)

    assert refusal.value.code == "not_live"
    assert stored(media) == []
    assert not get_image_model().objects.exists()


def test_a_bad_file_is_refused_before_anything_is_locked(event, host, monkeypatch):
    monkeypatch.setattr(images, "lock_editable_event", pytest.fail)
    monkeypatch.setattr(images, "get_cover_collection", pytest.fail)

    with pytest.raises(EventError) as refusal:
        replace_cover(event, files.upload(b"junk"), host)

    assert refusal.value.code == "invalid"


def test_a_failure_after_the_image_is_saved_keeps_the_old_cover(
    event, host, media, django_capture_on_commit_callbacks
):
    replace_cover(event, files.jpeg(), host)
    event.refresh_from_db()
    old, before = event.cover, stored(media)
    saved = []

    def fail(sender, instance, **kwargs):
        saved.extend(stored(media))
        raise RuntimeError("after the image was saved")

    post_save.connect(fail, sender=Event)
    try:
        with django_capture_on_commit_callbacks(execute=True):
            with pytest.raises(RuntimeError):
                replace_cover(event, files.jpeg(color=files.BLUE), host)
    finally:
        post_save.disconnect(fail, sender=Event)

    assert len(saved) == len(before) + 1  # The new file had been written.
    event.refresh_from_db()
    assert event.cover == old
    assert list(get_image_model().objects.all()) == [old]
    assert stored(media) == before


def test_a_failure_after_the_commit_keeps_the_live_file(
    event, host, media, monkeypatch, django_capture_on_commit_callbacks
):
    """A test never really commits, so ``atomic`` here ends as an outermost one
    does: the block, then its on_commit callbacks, in order."""

    @contextmanager
    def atomic_that_commits():
        with django_capture_on_commit_callbacks() as callbacks:
            with transaction.atomic():
                yield
        for callback in callbacks:
            callback()

    def fail():
        raise RuntimeError("a receiver's callback")

    def queue_failure(sender, instance, **kwargs):
        transaction.on_commit(fail)

    get_cover_collection()
    monkeypatch.setattr(
        images,
        "transaction",
        SimpleNamespace(atomic=atomic_that_commits, on_commit=transaction.on_commit),
    )
    post_save.connect(queue_failure, sender=Event)
    try:
        with pytest.raises(RuntimeError, match="receiver"):
            replace_cover(event, files.jpeg(), host)
    finally:
        post_save.disconnect(queue_failure, sender=Event)

    event.refresh_from_db()
    with event.cover.file.open("rb") as saved:
        assert saved.read()


def originals(media):
    return [name for name in stored(media) if name.startswith("original_images")]


def test_a_stale_copy_of_the_event_still_replaces_the_real_cover(
    event, host, media, django_capture_on_commit_callbacks
):
    first = Event.objects.get(pk=event.pk)
    second = Event.objects.get(pk=event.pk)
    assert first.cover is None and second.cover is None  # Both now cached.

    with django_capture_on_commit_callbacks(execute=True):
        replace_cover(first, files.jpeg(), host)
        replace_cover(second, files.jpeg(color=files.BLUE), host)

    assert get_image_model().objects.count() == 1
    assert len(originals(media)) == 1


@pytest.mark.parametrize("new", [True, False], ids=["replace", "remove"])
@pytest.mark.parametrize("why", ["library", "shared"])
def test_an_image_that_is_not_the_events_alone_is_only_unlinked(
    event, host, media, django_capture_on_commit_callbacks, why, new
):
    replace_cover(event, files.jpeg(), host)
    event.refresh_from_db()
    old = event.cover
    other = make_event(host)
    if why == "shared":
        other.cover = old
        other.save(update_fields=["cover"])
    else:
        old.collection = Collection.get_first_root_node()
        old.save(update_fields=["collection"])
    before = originals(media)

    with django_capture_on_commit_callbacks(execute=True):
        replace_cover(event, files.jpeg(color=files.BLUE) if new else None, host)

    event.refresh_from_db()
    assert event.cover != old
    assert get_image_model().objects.filter(pk=old.pk).exists()
    assert set(before) <= set(originals(media))
    other.refresh_from_db()
    assert other.cover == (old if why == "shared" else None)


@pytest.mark.parametrize("used", [True, False])
def test_a_cover_something_else_uses_is_kept(
    event, host, media, django_capture_on_commit_callbacks, used
):
    """The reference index is how Wagtail knows of an image inside a page's
    text. The tests of a host with pages fill it by saving one."""
    replace_cover(event, files.jpeg(), host)
    event.refresh_from_db()
    old = event.cover
    if used:
        ReferenceIndex.objects.create(
            base_content_type=ContentType.objects.get_for_model(Collection),
            content_type=ContentType.objects.get_for_model(Collection),
            object_id="1",
            to_content_type=ContentType.objects.get_for_model(old),
            to_object_id=str(old.pk),
            model_path="body",
            content_path="body",
            content_path_hash=uuid.uuid4(),
        )

    with django_capture_on_commit_callbacks(execute=True):
        replace_cover(event, None, host)

    assert get_image_model().objects.filter(pk=old.pk).exists() is used


# --- Removing the event -----------------------------------------------------


def test_removing_an_event_deletes_its_cover_on_commit(
    event, host, media, django_capture_on_commit_callbacks
):
    replace_cover(event, files.jpeg(), host)
    before = stored(media)
    assert len(before) == 2  # The original and its rendition.

    with django_capture_on_commit_callbacks() as callbacks:
        # ``event`` does not know of the cover: the locked row decides.
        removed = remove_event(event, actor=host)
    assert removed.cover is None
    assert not get_image_model().objects.exists()
    assert stored(media) == before
    for callback in callbacks:
        callback()

    assert stored(media) == []
    event.refresh_from_db()
    assert event.cover_id is None
    assert remove_event(event, actor=host).status == Event.REMOVED


def test_a_removal_that_fails_keeps_the_cover(
    event, host, media, django_capture_on_commit_callbacks
):
    replace_cover(event, files.jpeg(), host)
    before = stored(media)

    def fail(**kwargs):
        raise RuntimeError("a receiver")

    event_changed.connect(fail)
    try:
        with django_capture_on_commit_callbacks(execute=True):
            with pytest.raises(RuntimeError):
                remove_event(event, actor=host)
    finally:
        event_changed.disconnect(fail)

    event.refresh_from_db()
    assert (event.status, event.cover is None) == (Event.LIVE, False)
    assert stored(media) == before


@pytest.mark.parametrize("why", ["library", "shared", "no collection"])
def test_removing_an_event_keeps_a_cover_that_is_not_its_alone(
    event, host, media, django_capture_on_commit_callbacks, why, settings
):
    replace_cover(event, files.jpeg(), host)
    event.refresh_from_db()
    old = event.cover
    if why == "shared":
        Event.objects.filter(pk=make_event(host).pk).update(cover=old)
    elif why == "library":
        old.collection = Collection.get_first_root_node()
        old.save(update_fields=["collection"])
    else:
        settings.WAGTAILEVENTS_IMAGE_COLLECTION_NAME = "Renamed since"
    before, collections = stored(media), Collection.objects.count()

    with django_capture_on_commit_callbacks(execute=True):
        remove_event(event, actor=host)

    event.refresh_from_db()
    assert event.cover_id is None
    assert get_image_model().objects.filter(pk=old.pk).exists()
    assert stored(media) == before
    assert Collection.objects.count() == collections


# --- Size -------------------------------------------------------------------


def test_the_default_limits():
    assert get_setting("IMAGE_MAX_PIXELS") == 25_000_000
    assert get_setting("IMAGE_MAX_WIDTH") == 10_000
    assert get_setting("IMAGE_MAX_HEIGHT") == 10_000


@pytest.mark.parametrize(
    "size,kept",
    [
        ((5712, 4284), (2400, 1800)),
        ((4284, 5712), (1800, 2400)),
        ((10_000, 2500), (2400, 600)),
        ((2400, 100), (2400, 100)),
        ((2401, 2401), (2400, 2400)),
    ],
)
def test_a_large_photo_is_accepted_and_shrunk(size, kept):
    assert cleaned_image(files.jpeg(size)).size == kept


@pytest.mark.parametrize("size", [(5001, 5000), (10_001, 10), (10, 10_001)])
def test_beyond_the_default_limits_is_refused(size):
    with pytest.raises(EventError):
        clean_cover(files.jpeg(size))


def test_a_jpeg_is_decoded_at_a_smaller_scale(monkeypatch):
    decoded = []
    load = JpegImageFile.load

    def watch(image):
        decoded.append(image.size)
        return load(image)

    monkeypatch.setattr(JpegImageFile, "load", watch)

    clean_cover(files.jpeg((5712, 4284)))

    assert decoded and max(decoded) == (2856, 2142)


def test_a_large_sideways_photo_is_shrunk_upright():
    data = files.encode(files.halves((4800, 3600)), exif=files.phone_exif())

    image = cleaned_image(files.upload(data))

    assert image.size == (1800, 2400)
    assert files.close_to(image.getpixel((900, 100)), files.RED)
    assert files.close_to(image.getpixel((900, 2300)), files.BLUE)


def test_a_large_multi_frame_photo_is_shrunk():
    frames = [Image.new("RGB", (4800, 3600), c) for c in (files.RED, files.BLUE)]
    data = files.encode(frames[0], "MPO", save_all=True, append_images=frames[1:])

    image = cleaned_image(files.upload(data))

    assert image.size == (2400, 1800)
    assert files.close_to(image.getpixel((5, 5)), files.RED)


def large(mode, color, clear):
    """4801 wide, so that shrinking puts pixels across the clear edge. A 16-bit
    ``clear`` must be 0, the one value paste() writes faithfully."""
    image = Image.new(mode, (4801, 40), color)
    image.paste(clear, (0, 0, 2401, 40))
    return image


def large_palette_png():
    image = Image.new("P", (4801, 40), 1)
    image.putpalette([0, 0, 0, 255, 255, 255])
    image.paste(0, (0, 0, 2401, 40))
    return files.png(image, transparency=0)


@pytest.mark.parametrize(
    "uploaded",
    [
        lambda: files.png(large("RGBA", (255, 255, 255, 255), (0, 0, 0, 0))),
        lambda: files.png(large("LA", (255, 255), (0, 0))),
        lambda: files.png(large("L", 255, 0), transparency=0),
        lambda: files.png(
            large("RGB", (255, 255, 255), (0, 0, 0)), transparency=(0, 0, 0)
        ),
        lambda: files.png(large("I;16", 65535, 0), transparency=0),
        large_palette_png,
    ],
    ids=["rgba", "grey-alpha", "grey-key", "rgb-key", "grey16-key", "palette"],
)
def test_shrinking_leaves_no_dark_fringe(uploaded):
    image = cleaned_image(uploaded())

    assert image.size == (2400, 20)
    # White on white: anything darker leaked from under the clear pixels.
    assert min(low for low, _high in image.getextrema()) > 245


def test_only_the_keyed_value_of_16_bit_grey_is_clear():
    # The key, then a value sharing its high byte, then one sharing its low.
    # From bytes: paste() does not write 16-bit values faithfully.
    row = b"".join(
        value.to_bytes(2, "little") * 10 for value in (0x1234, 0x1200, 0x0034)
    )
    image = Image.frombytes("I;16", (30, 10), row * 10)
    assert [image.getpixel((x, 5)) for x in (5, 15, 25)] == [0x1234, 0x1200, 0x34]

    cleaned = cleaned_image(files.png(image, transparency=0x1234))

    assert files.close_to(cleaned.getpixel((5, 5)), WHITE, 3)
    assert cleaned.getpixel((15, 5))[0] < 40
    assert cleaned.getpixel((25, 5))[0] < 10
