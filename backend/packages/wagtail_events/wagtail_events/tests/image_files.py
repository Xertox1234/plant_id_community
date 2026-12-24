"""Image uploads built in code, for the cover tests."""

import io

from django.core.files.uploadedfile import SimpleUploadedFile
from PIL import Image

RED = (220, 20, 20)
BLUE = (20, 20, 220)
ORIENTATION = 0x0112
GPS_IFD = 0x8825


def encode(image, file_format="JPEG", **options) -> bytes:
    output = io.BytesIO()
    image.save(output, file_format, **options)
    return output.getvalue()


def upload(data: bytes, name="photo.jpg", content_type="image/jpeg"):
    return SimpleUploadedFile(name, data, content_type=content_type)


def jpeg(size=(60, 40), color=RED, name="photo.jpg", **options):
    return upload(encode(Image.new("RGB", size, color), **options), name)


def png(image, **options):
    return upload(encode(image, "PNG", **options), "picture.png", "image/png")


def halves(size=(60, 40)) -> Image.Image:
    """Red on the left, blue on the right."""
    image = Image.new("RGB", size, BLUE)
    image.paste(RED, (0, 0, size[0] // 2, size[1]))
    return image


def phone_exif(orientation=6) -> Image.Exif:
    """What a phone writes: how it was held, and where it was."""
    exif = Image.Exif()
    exif[ORIENTATION] = orientation
    exif[GPS_IFD] = {
        1: "N",
        2: (51.0, 2.0, 40.0),
        3: "W",
        4: (114.0, 4.0, 15.0),
    }
    return exif


def phone_jpeg(**options):
    """A landscape frame the camera says to turn a quarter turn clockwise, so
    the red left half belongs at the top."""
    data = encode(halves(), exif=phone_exif(), **options)
    with Image.open(io.BytesIO(data)) as check:
        assert check.getexif()[ORIENTATION] == 6
        assert check.getexif().get_ifd(GPS_IFD)[1] == "N"
    return upload(data, "IMG_20270501_home.jpg")


def close_to(pixel, color, tolerance=30) -> bool:
    return all(abs(a - b) <= tolerance for a, b in zip(pixel, color, strict=True))
