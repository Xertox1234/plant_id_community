"""Erasing a deleted account's Firestore data and Firebase login (Plan B, task 4)."""

from unittest.mock import MagicMock, patch

import pytest
from apps.garden_calendar.constants import MIRROR_REBUILD_LOCK_KEY
from apps.users.constants import (
    DELETED_ACCOUNT_REASON_SELF,
    ERASE_STEP_FIREBASE_AUTH,
    ERASE_STEP_FIRESTORE,
)
from apps.users.deletion import email_hash, erase_firebase_data
from apps.users.models import DeletedAccount
from celery.exceptions import SoftTimeLimitExceeded
from django.core.cache import cache
from firebase_admin import auth
from google.api_core.exceptions import GoogleAPIError

pytestmark = pytest.mark.django_db

UID = "firebase-uid-123"


@pytest.fixture
def record():
    return DeletedAccount.objects.create(
        user_id=None,
        email="gone@example.test",
        email_hash=email_hash("gone@example.test"),
        reason=DELETED_ACCOUNT_REASON_SELF,
        firebase_uid=UID,
    )


@pytest.fixture
def calls():
    """Mocked Firestore client and ``auth.delete_user`` sharing one call log."""
    manager = MagicMock()
    client = manager.client
    with (
        patch("apps.users.deletion.initialize_firebase", return_value=True),
        patch("apps.users.deletion.get_firestore_client", return_value=client),
        patch("firebase_admin.auth.delete_user", manager.delete_user),
    ):
        yield manager


def test_deletes_firestore_tree_then_login(record, calls):
    erase_firebase_data(record)

    user_doc = calls.client.collection.return_value.document.return_value
    calls.client.collection.assert_called_once_with("users")
    calls.client.collection.return_value.document.assert_called_once_with(UID)
    names = [
        c[0]
        for c in calls.mock_calls
        if c[0] in ("client.recursive_delete", "delete_user")
    ]
    assert names == ["client.recursive_delete", "delete_user"]
    calls.client.recursive_delete.assert_called_once_with(user_doc)
    calls.delete_user.assert_called_once_with(UID)
    record.refresh_from_db()
    assert record.steps_done == [ERASE_STEP_FIRESTORE, ERASE_STEP_FIREBASE_AUTH]


def test_user_not_found_counts_as_done(record, calls):
    calls.delete_user.side_effect = auth.UserNotFoundError("gone")

    erase_firebase_data(record)

    record.refresh_from_db()
    assert record.steps_done == [ERASE_STEP_FIRESTORE, ERASE_STEP_FIREBASE_AUTH]


def test_no_uid_marks_both_done_without_calls(record, calls):
    record.firebase_uid = ""
    record.save(update_fields=["firebase_uid"])

    erase_firebase_data(record)

    calls.client.recursive_delete.assert_not_called()
    calls.delete_user.assert_not_called()
    record.refresh_from_db()
    assert record.steps_done == [ERASE_STEP_FIRESTORE, ERASE_STEP_FIREBASE_AUTH]


def test_no_uid_needs_no_firebase_config(record):
    record.firebase_uid = ""
    record.save(update_fields=["firebase_uid"])
    with patch("apps.users.deletion.initialize_firebase", return_value=False):
        erase_firebase_data(record)
    record.refresh_from_db()
    assert record.steps_done == [ERASE_STEP_FIRESTORE, ERASE_STEP_FIREBASE_AUTH]


def test_a_finished_firestore_step_is_not_repeated(record, calls):
    record.steps_done = [ERASE_STEP_FIRESTORE]
    record.save(update_fields=["steps_done"])

    erase_firebase_data(record)

    calls.client.recursive_delete.assert_not_called()
    calls.delete_user.assert_called_once_with(UID)
    record.refresh_from_db()
    assert record.steps_done == [ERASE_STEP_FIRESTORE, ERASE_STEP_FIREBASE_AUTH]


def test_unconfigured_firebase_raises(record):
    with (
        patch("apps.users.deletion.initialize_firebase", return_value=False),
        patch("apps.users.deletion.get_firestore_client", return_value=None),
        patch("firebase_admin.auth.delete_user") as delete_user,
    ):
        with pytest.raises(RuntimeError, match="Firebase"):
            erase_firebase_data(record)
    delete_user.assert_not_called()
    record.refresh_from_db()
    assert record.steps_done == []


def test_unconfigured_firebase_raises_for_the_auth_step_too(record):
    record.steps_done = [ERASE_STEP_FIRESTORE]
    record.save(update_fields=["steps_done"])
    with (
        patch("apps.users.deletion.initialize_firebase", return_value=False),
        patch("firebase_admin.auth.delete_user") as delete_user,
    ):
        with pytest.raises(RuntimeError, match="Firebase"):
            erase_firebase_data(record)
    delete_user.assert_not_called()


def test_a_failed_firestore_delete_is_not_recorded_and_retries(record, calls):
    calls.client.recursive_delete.side_effect = [RuntimeError("boom"), None]

    with pytest.raises(RuntimeError, match="boom"):
        erase_firebase_data(record)
    record.refresh_from_db()
    assert record.steps_done == []
    calls.delete_user.assert_not_called()

    erase_firebase_data(record)
    record.refresh_from_db()
    assert record.steps_done == [ERASE_STEP_FIRESTORE, ERASE_STEP_FIREBASE_AUTH]
    assert calls.client.recursive_delete.call_count == 2


# ----------------- the erase vs an in-flight My Plants mirror rebuild (PR #1504)

USER_ID = 424242
LOCK_KEY = MIRROR_REBUILD_LOCK_KEY.format(user_id=USER_ID)


@pytest.fixture
def record_with_user_id(record):
    record.user_id = USER_ID
    record.save(update_fields=["user_id"])
    cache.delete(LOCK_KEY)
    yield record
    cache.delete(LOCK_KEY)


def test_erase_holds_the_rebuild_lock_while_it_deletes(record_with_user_id, calls):
    held = []
    calls.client.recursive_delete.side_effect = lambda ref: held.append(
        cache.get(LOCK_KEY)
    )

    erase_firebase_data(record_with_user_id)

    # No rebuild can start (and re-create documents) while the tree goes.
    assert held and held[0] is not None
    assert cache.get(LOCK_KEY) is None


def test_erase_waits_for_a_running_rebuild_then_deletes(record_with_user_id, calls):
    cache.add(LOCK_KEY, "rebuild", 120)
    waits = []

    def sleep(seconds):
        waits.append(seconds)
        if len(waits) == 3:
            cache.delete(LOCK_KEY)  # the rebuild finishes

    held = []
    calls.client.recursive_delete.side_effect = lambda ref: held.append(
        cache.get(LOCK_KEY)
    )
    with patch("apps.users.deletion.time.sleep", side_effect=sleep):
        erase_firebase_data(record_with_user_id)

    assert len(waits) == 3
    assert held and held[0] not in (None, "rebuild")
    calls.client.recursive_delete.assert_called_once()
    assert cache.get(LOCK_KEY) is None


def test_erase_is_never_skipped_when_the_lock_stays_busy(record_with_user_id, calls):
    cache.add(LOCK_KEY, "rebuild", 120)
    with patch("apps.users.deletion.time.sleep") as sleep:
        erase_firebase_data(record_with_user_id)

    assert sleep.call_count >= 1
    calls.client.recursive_delete.assert_called_once()
    # Not ours to release: the rebuild still owns it.
    assert cache.get(LOCK_KEY) == "rebuild"
    record_with_user_id.refresh_from_db()
    assert ERASE_STEP_FIRESTORE in record_with_user_id.steps_done


def test_erase_without_user_id_takes_no_lock(record, calls):
    with patch("apps.users.deletion.cache") as fake_cache:
        erase_firebase_data(record)
    fake_cache.add.assert_not_called()
    calls.client.recursive_delete.assert_called_once()


def test_erase_goes_ahead_when_the_cache_fails(record_with_user_id, calls):
    with patch("apps.users.deletion.cache") as fake_cache:
        fake_cache.add.side_effect = ConnectionError("redis down")
        erase_firebase_data(record_with_user_id)
    calls.client.recursive_delete.assert_called_once()
    fake_cache.delete.assert_not_called()


def test_erase_lock_wait_does_not_swallow_the_soft_time_limit(
    record_with_user_id, calls
):
    with patch("apps.users.deletion.cache") as fake_cache:
        fake_cache.add.side_effect = SoftTimeLimitExceeded()
        with pytest.raises(SoftTimeLimitExceeded):
            erase_firebase_data(record_with_user_id)
    calls.client.recursive_delete.assert_not_called()


def test_a_failed_erase_releases_its_lock_and_is_not_recorded(
    record_with_user_id, calls
):
    calls.client.recursive_delete.side_effect = GoogleAPIError("boom")
    with pytest.raises(GoogleAPIError):
        erase_firebase_data(record_with_user_id)
    record_with_user_id.refresh_from_db()
    assert ERASE_STEP_FIRESTORE not in record_with_user_id.steps_done
    assert cache.get(LOCK_KEY) is None


def test_erase_does_not_release_a_lock_it_no_longer_holds(record_with_user_id, calls):
    """Its lock expired mid-delete and a rebuild took the key: not ours."""

    def lock_taken_over(ref):
        cache.set(LOCK_KEY, "rebuild", 120)

    calls.client.recursive_delete.side_effect = lock_taken_over
    erase_firebase_data(record_with_user_id)
    assert cache.get(LOCK_KEY) == "rebuild"
