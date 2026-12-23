import io
import logging

import pytest
from django.contrib.auth import get_user_model
from django.db import IntegrityError
from PIL import Image, ImageCms
from wagtail.images import get_image_model
from wagtail.models import Collection
from wagtail_events import images
from wagtail_events.images import clean_cover, get_cover_collection, replace_cover
from wagtail_events.inputs import EventError
from wagtail_events.tests import image_files as files
from wagtail_events.tests.factories import make_event

WHITE = (255, 255, 255)


@pytest.fixture(autouse=True)
def media(settings, tmp_path):
    """Files stay in a throwaway folder, and renditions out of any cache."""
    settings.MEDIA_ROOT = str(tmp_path)
    settings.CACHES = {
        **settings.CACHES,
        "renditions": {"BACKEND": "django.core.cache.backends.dummy.DummyCache"},
    }
    return tmp_path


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


@pytest.mark.parametrize("status", ["cancelled", "removed"])
def test_a_dead_event_takes_no_cover_and_keeps_no_file(event, host, media, status):
    event.status = status
    event.save(update_fields=["status"])

    with pytest.raises(EventError) as refusal:
        replace_cover(event, files.jpeg(), host)

    assert refusal.value.code == "not_live"
    assert stored(media) == []
    assert not get_image_model().objects.exists()


def test_a_bad_file_is_refused_before_anything_is_locked(event, host, monkeypatch):
    monkeypatch.setattr(images, "lock_live_event", pytest.fail)

    with pytest.raises(EventError) as refusal:
        replace_cover(event, files.upload(b"junk"), host)

    assert refusal.value.code == "invalid"


# Real commits are needed: the replaced file is deleted by an on_commit
# callback, and the failure below happens at COMMIT itself. docs/rules/testing.md
# bans transaction=True because its teardown flush deletes Wagtail's seeded
# rows; pytest-django runs these after every ordinary test, and the fixture
# below puts back the one row they need.
@pytest.fixture
def committed_event(transactional_db, clock):
    if Collection.get_first_root_node() is None:
        Collection.add_root(name="Root")
    host = get_user_model().objects.create_user(username="committer")
    return make_event(host)


def test_a_commit_that_fails_keeps_the_old_cover_and_drops_the_new_file(
    committed_event, media
):
    host = committed_event.host
    replace_cover(committed_event, files.jpeg(), host)
    committed_event.refresh_from_db()
    old, before = committed_event.cover, stored(media)
    # No such user: the deferred foreign key fails when the transaction commits.
    ghost = get_user_model()(pk=host.pk + 1000, username="ghost")

    with pytest.raises(IntegrityError):
        replace_cover(committed_event, files.jpeg(color=files.BLUE), ghost)

    committed_event.refresh_from_db()
    assert committed_event.cover == old
    assert list(get_image_model().objects.all()) == [old]
    assert stored(media) == before
