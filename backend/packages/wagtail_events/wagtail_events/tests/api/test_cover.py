import pytest
from django.db import connection
from django.test.utils import CaptureQueriesContext
from PIL import Image
from wagtail.images import get_image_model
from wagtail_events.images import get_cover_collection
from wagtail_events.tests import image_files as files
from wagtail_events.tests.api.conftest import refused, url, with_cover
from wagtail_events.tests.factories import make_event

pytestmark = pytest.mark.usefixtures("clock")


@pytest.fixture
def event(clock, host):
    return make_event(host)


def put(client, event, uploaded):
    body = {} if uploaded is None else {"image": uploaded}
    return client.put(url("event-cover", event.slug), body, format="multipart")


def delete(client, event):
    return client.delete(url("event-cover", event.slug))


def stored(media):
    return sorted(str(p.relative_to(media)) for p in media.rglob("*") if p.is_file())


def test_the_host_sets_a_cover_and_gets_the_event_back(client_for, host, event, sent):
    client = client_for(host)

    response = put(client, event, files.phone_jpeg())

    assert response.status_code == 200, response.content
    assert response["Cache-Control"] == "private, no-store"
    body = response.json()
    assert body == client.get(url("event-detail", event.slug)).json()
    assert "fill-800x450" in body["cover_url"]
    assert "original_images" not in response.content.decode()
    assert sent == []


def test_wrong_type_renamed_to_jpg_400(client_for, host, event):
    uploaded = files.upload(files.encode(files.halves(), "BMP"), "cover.jpg")

    refused(put(client_for(host), event, uploaded), 400, "invalid", "image")
    assert not get_image_model().objects.exists()


def test_too_large_400(client_for, host, event, settings):
    settings.WAGTAILEVENTS_IMAGE_MAX_SIZE_BYTES = 100

    refused(put(client_for(host), event, files.jpeg()), 400, "invalid", "image")


@pytest.mark.parametrize(
    "uploaded",
    [
        None,
        "a string, not a file",
        files.upload(b""),
        files.upload(files.encode(files.halves((400, 300)))[:400]),
    ],
    ids=["missing", "text part", "empty", "truncated"],
)
def test_no_usable_image_part_400(client_for, host, event, uploaded):
    refused(put(client_for(host), event, uploaded), 400, "invalid", "image")


def test_too_many_pixels_400(client_for, host, event, settings):
    settings.WAGTAILEVENTS_IMAGE_MAX_PIXELS = 100

    refused(put(client_for(host), event, files.jpeg()), 400, "invalid", "image")


def test_a_json_body_is_415(client_for, host, event):
    response = client_for(host).put(
        url("event-cover", event.slug), {"image": "x"}, format="json"
    )

    assert response.status_code == 415


def test_sideways_photo_is_upright(client_for, host, event):
    put(client_for(host), event, files.phone_jpeg())

    event.refresh_from_db()
    with event.cover.file.open("rb") as saved, Image.open(saved) as image:
        assert image.size == (40, 60)
        assert not image.getexif() and "exif" not in image.info
    rendition = event.cover.get_rendition("fill-800x450")
    with rendition.file.open("rb") as saved, Image.open(saved) as image:
        assert not image.getexif() and "exif" not in image.info


def test_cover_goes_in_its_own_collection(client_for, host, event):
    put(client_for(host), event, files.jpeg())

    event.refresh_from_db()
    assert event.cover.collection == get_cover_collection()
    assert event.cover.collection.name == "Event covers"
    assert event.cover.uploaded_by_user == host


def test_viewing_the_page_after_an_upload_writes_nothing(client_for, host, event):
    put(client_for(host), event, files.jpeg())

    with CaptureQueriesContext(connection) as queries:
        response = client_for().get(url("event-detail", event.slug))

    assert response.json()["cover_url"]
    writes = [
        q["sql"]
        for q in queries.captured_queries
        if q["sql"].startswith(("INSERT", "UPDATE", "DELETE"))
    ]
    assert writes == []


def test_a_rendition_that_fails_still_answers_200(client_for, host, event, monkeypatch):
    def fail(*args, **kwargs):
        raise RuntimeError("no room")

    monkeypatch.setattr(get_image_model(), "get_rendition", fail)

    response = put(client_for(host), event, files.jpeg())

    assert response.status_code == 200, response.content
    assert response.json()["cover_url"] is None
    event.refresh_from_db()
    assert event.cover is not None


def test_only_host_or_staff(client_for, host, member, staff, bare_staff, event):
    with_cover(event)
    cover = event.cover

    refusals = [(None, 401), (member, 403), (bare_staff, 403)]
    for user, status in refusals:
        client = client_for(user)
        assert put(client, event, files.jpeg()).status_code == status
        assert delete(client, event).status_code == status
    event.refresh_from_db()
    assert event.cover == cover

    assert put(client_for(staff), event, files.jpeg()).status_code == 200
    assert delete(client_for(staff), event).status_code == 200


def test_delete_takes_the_cover_off(client_for, host, event, sent):
    put(client_for(host), event, files.jpeg())

    response = delete(client_for(host), event)

    assert response.status_code == 200, response.content
    assert response.json()["cover_url"] is None
    assert response.json()["slug"] == event.slug
    assert not get_image_model().objects.exists()
    assert sent == []


def test_delete_without_a_cover_changes_nothing(client_for, host, event, sent):
    before = event.updated_at

    response = delete(client_for(host), event)

    assert response.status_code == 200, response.content
    event.refresh_from_db()
    assert event.updated_at == before and sent == []


def test_a_cancelled_events_cover_can_change_and_go(client_for, host, event):
    with_cover(event)
    event.status = "cancelled"
    event.save(update_fields=["status"])

    old = event.cover

    assert put(client_for(host), event, files.jpeg()).status_code == 200
    event.refresh_from_db()
    assert event.cover not in (None, old)
    assert delete(client_for(host), event).status_code == 200
    event.refresh_from_db()
    assert event.cover is None


def test_a_removed_event_is_404(client_for, host, member, event):
    event.status = "removed"
    event.save(update_fields=["status"])

    for user in (host, member):
        assert put(client_for(user), event, files.jpeg()).status_code == 404
        assert delete(client_for(user), event).status_code == 404


def test_replacing_deletes_the_old_file(
    client_for, host, event, tmp_path, django_capture_on_commit_callbacks
):
    client = client_for(host)
    assert put(client, event, files.jpeg()).status_code == 200
    first = stored(tmp_path)
    assert len(first) == 2  # The original and its rendition.

    with django_capture_on_commit_callbacks(execute=False):
        assert put(client, event, files.jpeg(color=files.BLUE)).status_code == 200
    assert set(first) <= set(stored(tmp_path))  # Not before the commit.

    second = [name for name in stored(tmp_path) if name not in first]
    with django_capture_on_commit_callbacks(execute=True):
        assert put(client, event, files.jpeg()).status_code == 200
    assert not set(second) & set(stored(tmp_path))
    assert get_image_model().objects.count() == 1


def test_removing_deletes_the_file_after_the_commit(
    client_for, host, event, tmp_path, django_capture_on_commit_callbacks
):
    client = client_for(host)
    assert put(client, event, files.jpeg()).status_code == 200
    first = stored(tmp_path)

    with django_capture_on_commit_callbacks(execute=False) as callbacks:
        assert delete(client, event).status_code == 200
    assert stored(tmp_path) == first

    for callback in callbacks:
        callback()
    assert stored(tmp_path) == []
    assert not get_image_model().objects.exists()
