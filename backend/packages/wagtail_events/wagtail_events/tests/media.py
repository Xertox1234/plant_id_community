"""Where the tests write their files. A host site's tests may import it too."""

import pytest
from django.core.files.storage import default_storage


@pytest.fixture
def local_media(settings, tmp_path):
    """Files stay in a throwaway folder. The storage is pinned as well: on a
    machine set up for cloud storage, ``MEDIA_ROOT`` alone would do nothing and
    the tests would write to the real bucket."""
    settings.MEDIA_ROOT = str(tmp_path)
    settings.STORAGES = {
        **settings.STORAGES,
        "default": {
            "BACKEND": "django.core.files.storage.FileSystemStorage",
            "OPTIONS": {"location": str(tmp_path)},
        },
    }
    assert getattr(default_storage, "location", None) == str(tmp_path)
    return tmp_path
