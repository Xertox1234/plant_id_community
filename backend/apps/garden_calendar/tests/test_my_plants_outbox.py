"""The My Plants outbox pickup: Firestore action docs in, status written back.

Only the Firestore client is faked; the database is real.
"""

import uuid
from datetime import datetime, timedelta
from unittest.mock import MagicMock, patch

import pytest
from apps.garden_calendar.constants import (
    ACTIONS_COLLECTION,
    OUTBOX_LOCK_KEY,
    OUTBOX_LOCK_SECONDS,
    OUTBOX_SWEEP_CURSOR_KEY,
    OUTBOX_SWEEP_MINUTES,
    OUTBOX_SWEEP_SOFT_TIME_LIMIT,
    OUTBOX_SWEEP_TIME_LIMIT,
    REJECTED_ACTION_KEEP_DAYS,
)
from apps.garden_calendar.models import CareLog, MyPlantsAction
from apps.garden_calendar.services import my_plants_actions
from apps.garden_calendar.services.my_plants import plant_from_kept_scan
from apps.garden_calendar.services.my_plants_outbox import (
    OutboxUnavailable,
    process_user_outbox,
)
from apps.garden_calendar.tasks import sweep_my_plants_actions
from apps.plant_identification.scan_models import ScanJob
from celery.exceptions import SoftTimeLimitExceeded
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.utils import timezone
from firebase_admin import firestore
from google.api_core.exceptions import (
    DeadlineExceeded,
    FailedPrecondition,
    GatewayTimeout,
    InternalServerError,
    InvalidArgument,
    NotFound,
    PermissionDenied,
    ResourceExhausted,
    RetryError,
    ServiceUnavailable,
    TooManyRequests,
    Unauthenticated,
)
from google.auth.exceptions import RefreshError
from rest_framework.test import APIClient

pytestmark = pytest.mark.django_db

CLIENT_PATH = "apps.garden_calendar.services.my_plants_outbox.get_firestore_client"
FLUSH_URL = "/api/v1/calendar/api/my-plants/actions/flush/"


@pytest.fixture(autouse=True)
def _clear_cache():
    cache.clear()
    yield
    cache.clear()


def _user(name="outbox-owner", uid="uid-outbox-1"):
    return get_user_model().objects.create_user(
        username=name,
        email=f"{name}@example.com",
        password="x" * 16,
        firebase_uid=uid,
    )


@pytest.fixture
def user():
    return _user()


def _plant(user):
    job = ScanJob.objects.create(
        user=user,
        mode="identify",
        status="done",
        decision="kept",
        result={
            "plant_name": "Monty",
            "scientific_name": "Monstera",
            "diagnosis": None,
        },
        local_date=timezone.now().date(),
    )
    return plant_from_kept_scan(job)


def _doc(doc_id, data):
    doc = MagicMock()
    doc.id = doc_id
    doc.to_dict.return_value = data
    doc.reference = MagicMock(name=f"ref-{doc_id}")
    return doc


def _log(plant, seconds=0, activity="watering"):
    return {
        "type": "log_care",
        "payload": {"plant": str(plant.uuid), "activity": activity},
        "client_ts": timezone.now() + timedelta(seconds=seconds),
    }


def _client(docs):
    client = MagicMock()
    collection = client.collection.return_value.document.return_value.collection
    collection.return_value.stream.side_effect = lambda: iter(docs)
    return client


def _marked(doc, reason):
    doc.reference.update.assert_called_once_with(
        {
            "status": "rejected",
            "reason": reason,
            "processed_at": firestore.SERVER_TIMESTAMP,
        }
    )
    doc.reference.delete.assert_not_called()


# ------------------------------------------------------------- the service


def test_reads_the_users_actions_collection(user):
    client = _client([])
    with patch(CLIENT_PATH, return_value=client):
        assert process_user_outbox(user) == []
    client.collection.assert_called_once_with("users")
    client.collection.return_value.document.assert_called_once_with("uid-outbox-1")
    client.collection.return_value.document.return_value.collection.assert_called_once_with(
        ACTIONS_COLLECTION
    )


def test_applied_docs_deleted_rejected_docs_marked(user):
    plant = _plant(user)
    applied = _doc("a-1", _log(plant))
    gone = _doc(
        "a-2",
        {
            "type": "log_care",
            "payload": {"plant": str(uuid.uuid4()), "activity": "watering"},
            "client_ts": timezone.now(),
        },
    )
    with patch(CLIENT_PATH, return_value=_client([applied, gone])):
        results = process_user_outbox(user)

    assert {(r.action_id, r.status, r.reason) for r in results} == {
        ("a-1", "applied", ""),
        ("a-2", "rejected", "plant_gone"),
    }
    applied.reference.delete.assert_called_once_with()
    applied.reference.update.assert_not_called()
    _marked(gone, "plant_gone")
    assert CareLog.objects.filter(plant=plant).count() == 1


def test_flush_and_sweep_same_doc_applies_once(user):
    plant = _plant(user)
    doc = _doc("same-1", _log(plant))
    client = _client([doc])
    real_log_care = my_plants_actions.service.log_care
    with (
        patch(CLIENT_PATH, return_value=client),
        patch.object(
            my_plants_actions.service, "log_care", side_effect=real_log_care
        ) as spy,
    ):
        first = process_user_outbox(user)
        second = process_user_outbox(user)

    assert [r.status for r in first] == ["applied"]
    assert [r.status for r in second] == ["applied"]
    assert spy.call_count == 1
    assert MyPlantsAction.objects.filter(user=user, action_id="same-1").count() == 1
    assert CareLog.objects.filter(plant=plant).count() == 1
    # The second pass found the stored result and only deleted the doc.
    assert doc.reference.delete.call_count == 2
    doc.reference.update.assert_not_called()


def test_lock_held_returns_empty(user):
    key = OUTBOX_LOCK_KEY.format(user_id=user.pk)
    cache.add(key, 1, 60)
    client = _client([_doc("x", _log(_plant(user)))])
    with patch(CLIENT_PATH, return_value=client):
        assert process_user_outbox(user) == []
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.assert_not_called()
    # Another pickup's lock is not ours to release.
    assert cache.get(key) == 1


def test_lock_released_after_a_run(user):
    with patch(CLIENT_PATH, return_value=_client([])):
        process_user_outbox(user)
    assert cache.get(OUTBOX_LOCK_KEY.format(user_id=user.pk)) is None


def test_lock_released_when_the_read_fails(user):
    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = RuntimeError("boom")
    with patch(CLIENT_PATH, return_value=client), pytest.raises(RuntimeError):
        process_user_outbox(user)
    assert cache.get(OUTBOX_LOCK_KEY.format(user_id=user.pk)) is None


def test_no_firebase_uid_is_a_no_op():
    nobody = get_user_model().objects.create_user(
        username="no-uid", email="no-uid@example.com", password="x" * 16
    )
    with patch(CLIENT_PATH) as get_client:
        assert process_user_outbox(nobody) == []
    get_client.assert_not_called()


def test_no_client_raises_unavailable(user):
    with patch(CLIENT_PATH, return_value=None), pytest.raises(OutboxUnavailable):
        process_user_outbox(user)


def test_malformed_doc_rejected_invalid_payload(user):
    plant = _plant(user)
    no_payload = _doc("m-1", {"type": "log_care", "client_ts": timezone.now()})
    string_ts = _doc(
        "m-2",
        {
            "type": "log_care",
            "payload": {"plant": str(plant.uuid), "activity": "watering"},
            "client_ts": "2026-12-18T10:00:00Z",
        },
    )
    bad_type = _doc("m-3", {"type": 7, "payload": {}, "client_ts": timezone.now()})
    long_id = _doc("x" * 65, _log(plant))
    payload_list = _doc(
        "m-5", {"type": "log_care", "payload": ["no"], "client_ts": timezone.now()}
    )
    docs = [no_payload, string_ts, bad_type, long_id, payload_list]
    with (
        patch(CLIENT_PATH, return_value=_client(docs)),
        patch(
            "apps.garden_calendar.services.my_plants_outbox.apply_actions",
            wraps=my_plants_actions.apply_actions,
        ) as apply,
    ):
        results = process_user_outbox(user)

    for doc in docs:
        _marked(doc, "invalid_payload")
    assert sorted(r.action_id for r in results) == sorted(d.id for d in docs)
    assert {(r.status, r.reason) for r in results} == {("rejected", "invalid_payload")}
    # Marked directly: never handed to apply_actions, no audit row.
    for call in apply.call_args_list:
        assert call.args[1] == []
    assert MyPlantsAction.objects.count() == 0
    assert CareLog.objects.count() == 0


def test_naive_client_ts_is_read_as_utc(user):
    plant = _plant(user)
    naive = _doc(
        "n-1",
        {
            "type": "log_care",
            "payload": {"plant": str(plant.uuid), "activity": "watering"},
            "client_ts": datetime(2026, 12, 18, 10, 0, 0),
        },
    )
    aware = _doc("n-2", _log(plant, activity="fertilizing"))
    with patch(CLIENT_PATH, return_value=_client([naive, aware])):
        results = process_user_outbox(user)

    assert [r.status for r in results] == ["applied", "applied"]
    row = MyPlantsAction.objects.get(action_id="n-1")
    assert row.client_ts == datetime(
        2026, 12, 18, 10, 0, 0, tzinfo=timezone.get_fixed_timezone(0)
    )


def test_error_result_leaves_doc_untouched(user):
    plant = _plant(user)
    doc = _doc("e-1", _log(plant))
    with (
        patch(CLIENT_PATH, return_value=_client([doc])),
        patch.object(my_plants_actions, "_run", side_effect=RuntimeError("db down")),
    ):
        results = process_user_outbox(user)

    assert [(r.status, r.reason) for r in results] == [("rejected", "error")]
    doc.reference.delete.assert_not_called()
    doc.reference.update.assert_not_called()
    assert MyPlantsAction.objects.count() == 0


def test_old_rejected_docs_cleaned(user):
    now = timezone.now()
    old = _doc(
        "r-old",
        {
            "type": "log_care",
            "status": "rejected",
            "reason": "plant_gone",
            "processed_at": now - timedelta(days=REJECTED_ACTION_KEEP_DAYS + 1),
        },
    )
    recent = _doc(
        "r-new",
        {
            "type": "log_care",
            "status": "rejected",
            "reason": "plant_gone",
            "processed_at": now - timedelta(days=1),
        },
    )
    no_time = _doc("r-none", {"status": "rejected", "reason": "plant_gone"})
    with (
        patch(CLIENT_PATH, return_value=_client([old, recent, no_time])),
        patch("apps.garden_calendar.services.my_plants_outbox.apply_actions") as apply,
    ):
        apply.return_value = []
        assert process_user_outbox(user) == []

    old.reference.delete.assert_called_once_with()
    for doc in (recent, no_time):
        doc.reference.delete.assert_not_called()
        doc.reference.update.assert_not_called()
    # Already-processed docs are never applied again.
    for call in apply.call_args_list:
        assert call.args[1] == []


# ---------------------------------------------------------- the endpoint


@pytest.fixture
def api(user):
    c = APIClient()
    c.force_authenticate(user=user)
    return c


def test_flush_endpoint_200_shape(api, user):
    plant = _plant(user)
    docs = [
        _doc("f-1", _log(plant)),
        _doc(
            "f-2",
            {
                "type": "log_care",
                "payload": {"plant": str(uuid.uuid4()), "activity": "watering"},
                "client_ts": timezone.now(),
            },
        ),
        _doc("f-3", {"type": "log_care", "client_ts": timezone.now()}),
    ]
    with patch(CLIENT_PATH, return_value=_client(docs)):
        response = api.post(FLUSH_URL)

    assert response.status_code == 200
    body = response.json()
    assert body["applied"] == 1
    assert sorted(body["rejected"], key=lambda r: r["action_id"]) == [
        {"action_id": "f-2", "reason": "plant_gone"},
        {"action_id": "f-3", "reason": "invalid_payload"},
    ]


def test_flush_endpoint_leaves_error_results_out(api, user):
    plant = _plant(user)
    with (
        patch(CLIENT_PATH, return_value=_client([_doc("f-e", _log(plant))])),
        patch.object(my_plants_actions, "_run", side_effect=RuntimeError("secret")),
    ):
        response = api.post(FLUSH_URL)

    assert response.status_code == 200
    assert response.json() == {"applied": 0, "rejected": []}
    assert "secret" not in response.content.decode()


def test_flush_endpoint_503_when_firebase_unavailable(api):
    with patch(CLIENT_PATH, return_value=None):
        response = api.post(FLUSH_URL)

    assert response.status_code == 503
    body = response.json()
    assert body["code"] == "firebase_unavailable"
    assert body["error"] is True
    assert "Firestore client unavailable" not in response.content.decode()


def test_flush_endpoint_503_when_firestore_call_fails(api):
    from google.api_core.exceptions import ServiceUnavailable

    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = ServiceUnavailable("backend 10.0.0.1")
    with patch(CLIENT_PATH, return_value=client):
        response = api.post(FLUSH_URL)

    assert response.status_code == 503
    assert response.json()["code"] == "firebase_unavailable"
    assert "10.0.0.1" not in response.content.decode()


@pytest.mark.parametrize(
    "exc",
    [
        RetryError("deadline exceeded 10.0.0.1", cause=ServiceUnavailable("down")),
        RefreshError("offline 10.0.0.1"),
    ],
    ids=["retry-error", "auth-refresh-error"],
)
def test_flush_endpoint_503_when_firestore_gives_up(api, user, exc):
    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = exc
    with patch(CLIENT_PATH, return_value=client):
        response = api.post(FLUSH_URL)

    assert response.status_code == 503
    assert response.json()["code"] == "firebase_unavailable"
    assert "10.0.0.1" not in response.content.decode()
    assert cache.get(OUTBOX_LOCK_KEY.format(user_id=user.pk)) is None


def test_sweep_stops_when_firestore_retry_gives_up():
    _plant(_user("sweep-r1", "uid-r1"))
    _plant(_user("sweep-r2", "uid-r2"))
    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = RetryError(
        "deadline exceeded", cause=ServiceUnavailable("down")
    )
    with patch(CLIENT_PATH, return_value=client):
        assert sweep_my_plants_actions() == 0
    assert stream.return_value.stream.call_count == 1


def test_flush_requires_auth():
    response = APIClient().post(FLUSH_URL)
    assert response.status_code == 401


def test_flush_is_rate_limited(api):
    from apps.garden_calendar.api.my_plants_views import MyPlantViewSet

    assert "flush" in MyPlantViewSet._throttled_actions
    with patch(CLIENT_PATH, return_value=_client([])):
        codes = [api.post(FLUSH_URL).status_code for _ in range(31)]
    assert codes[:30] == [200] * 30
    assert codes[30] == 429


# ------------------------------------------------------------- the sweep


def test_sweep_continues_after_one_user_fails():
    first = _user("sweep-a", "uid-a")
    second = _user("sweep-b", "uid-b")
    _plant(first)
    _plant(second)
    _plant(second)  # two plants: still one pickup for this user
    no_plants = _user("sweep-c", "uid-c")
    no_uid = get_user_model().objects.create_user(
        username="sweep-d", email="sweep-d@example.com", password="x" * 16
    )
    _plant(no_uid)
    kept_scan_only = _user("sweep-e", "uid-e")
    ScanJob.objects.create(
        user=kept_scan_only,
        mode="identify",
        status="done",
        decision="kept",
        result={},
        local_date=timezone.now().date(),
    )
    seen = []

    def fake(u):
        seen.append(u.pk)
        if u.pk == first.pk:
            raise RuntimeError("boom")
        return []

    with patch("apps.garden_calendar.tasks.process_user_outbox", side_effect=fake):
        processed = sweep_my_plants_actions()

    assert sorted(seen) == sorted([first.pk, second.pk, kept_scan_only.pk])
    assert no_plants.pk not in seen
    assert processed == 2


def test_sweep_without_firestore_stops_once():
    _plant(_user("sweep-x", "uid-x"))
    _plant(_user("sweep-y", "uid-y"))
    with patch(
        "apps.garden_calendar.tasks.process_user_outbox",
        side_effect=OutboxUnavailable("no client"),
    ) as process:
        assert sweep_my_plants_actions() == 0
    assert process.call_count == 1


def test_beat_entry_runs_every_sweep_interval():
    entry = settings.CELERY_BEAT_SCHEDULE["my-plants-outbox-sweep"]
    assert entry["task"] == "apps.garden_calendar.tasks.sweep_my_plants_actions"
    assert entry["schedule"]._orig_minute == f"*/{OUTBOX_SWEEP_MINUTES}"


# ------------------------------------------- accounts pending deletion


def _deactivate(user):
    get_user_model().objects.filter(pk=user.pk).update(is_active=False)
    user.refresh_from_db()


def test_inactive_user_outbox_is_not_read(user):
    _deactivate(user)
    client = _client([])
    with patch(CLIENT_PATH, return_value=client):
        assert process_user_outbox(user) == []
    client.collection.assert_not_called()


def test_sweep_skips_inactive_users():
    active = _user("sweep-active", "uid-active")
    _plant(active)
    leaving = _user("sweep-leaving", "uid-leaving")
    _plant(leaving)
    _deactivate(leaving)
    seen = []
    with patch(
        "apps.garden_calendar.tasks.process_user_outbox",
        side_effect=lambda u: seen.append(u.pk) or [],
    ):
        assert sweep_my_plants_actions() == 1
    assert seen == [active.pk]


# ------------------------------------------- a doc deleted under the pickup


def test_doc_gone_before_write_back_does_not_stop_the_pickup(user):
    plant = _plant(user)
    applied = _doc("a-applied", _log(plant))
    applied.reference.delete.side_effect = NotFound("gone")
    malformed = _doc("a-malformed", {"type": "log_care"})
    malformed.reference.update.side_effect = NotFound("gone")
    old = _doc(
        "a-old",
        {
            "status": "rejected",
            "reason": "plant_gone",
            "processed_at": timezone.now()
            - timedelta(days=REJECTED_ACTION_KEEP_DAYS + 1),
        },
    )
    old.reference.delete.side_effect = NotFound("gone")
    with patch(CLIENT_PATH, return_value=_client([applied, malformed, old])):
        results = process_user_outbox(user)
    assert sorted(r.action_id for r in results) == ["a-applied", "a-malformed"]
    assert CareLog.objects.filter(plant=plant).count() == 1


def test_sweep_goes_on_after_a_doc_vanishes():
    first = _user("vanish-a", "uid-va")
    second = _user("vanish-b", "uid-vb")
    plant_a = _plant(first)
    _plant(second)
    doc = _doc("v-1", _log(plant_a))
    doc.reference.delete.side_effect = NotFound("gone")
    client = _client([doc])
    with patch(CLIENT_PATH, return_value=client):
        assert sweep_my_plants_actions() == 2


# ------------------------------------------- the sweep's time limit (PR #1504)


def test_apply_actions_reraises_the_soft_time_limit(user):
    plant = _plant(user)
    action = {"action_id": "t-1", **_log(plant)}
    action["action_type"] = action.pop("type")
    with patch.object(
        my_plants_actions, "apply_action", side_effect=SoftTimeLimitExceeded()
    ):
        with pytest.raises(SoftTimeLimitExceeded):
            my_plants_actions.apply_actions(user, [action])


def test_outbox_lock_released_on_the_soft_time_limit(user):
    plant = _plant(user)
    with (
        patch(CLIENT_PATH, return_value=_client([_doc("t-2", _log(plant))])),
        patch(
            "apps.garden_calendar.services.my_plants_outbox.apply_actions",
            side_effect=SoftTimeLimitExceeded(),
        ),
    ):
        with pytest.raises(SoftTimeLimitExceeded):
            process_user_outbox(user)
    assert cache.get(OUTBOX_LOCK_KEY.format(user_id=user.pk)) is None


def test_sweep_has_its_own_time_limits_inside_the_beat_interval():
    assert sweep_my_plants_actions.soft_time_limit == OUTBOX_SWEEP_SOFT_TIME_LIMIT
    assert sweep_my_plants_actions.time_limit == OUTBOX_SWEEP_TIME_LIMIT
    assert OUTBOX_SWEEP_SOFT_TIME_LIMIT < OUTBOX_SWEEP_TIME_LIMIT
    assert OUTBOX_SWEEP_TIME_LIMIT < OUTBOX_SWEEP_MINUTES * 60


def _three_owners():
    owners = [_user(f"cursor-{n}", f"uid-cursor-{n}") for n in "abc"]
    for owner in owners:
        _plant(owner)
    return [owner.pk for owner in owners]


def test_sweep_soft_time_limit_reraises_and_next_run_resumes():
    a, b, c = _three_owners()
    seen = []

    def interrupted(u):
        seen.append(u.pk)
        if u.pk == b:
            raise SoftTimeLimitExceeded()
        return []

    with patch(
        "apps.garden_calendar.tasks.process_user_outbox", side_effect=interrupted
    ):
        with pytest.raises(SoftTimeLimitExceeded):
            sweep_my_plants_actions()
    assert seen == [a, b]

    seen.clear()
    with patch(
        "apps.garden_calendar.tasks.process_user_outbox",
        side_effect=lambda u: seen.append(u.pk) or [],
    ):
        assert sweep_my_plants_actions() == 2
    # Starts at the interrupted owner. The wrap stops before the cursor's
    # owner, which the first run already finished.
    assert seen == [b, c]
    # A full pass clears the cursor: the next run starts at the lowest pk.
    assert cache.get(OUTBOX_SWEEP_CURSOR_KEY) is None


def test_sweep_moves_past_an_owner_that_times_out_twice(caplog):
    a, b, c = _three_owners()
    seen = []

    def b_always_slow(u):
        seen.append(u.pk)
        if u.pk == b:
            raise SoftTimeLimitExceeded()
        return []

    with patch(
        "apps.garden_calendar.tasks.process_user_outbox", side_effect=b_always_slow
    ):
        for _ in range(2):
            with pytest.raises(SoftTimeLimitExceeded):
                sweep_my_plants_actions()
        assert seen == [a, b, b]
        seen.clear()
        # The third run no longer starts with b: the owners after it get a turn.
        assert sweep_my_plants_actions() == 2
    assert seen == [c, a]
    errors = [r for r in caplog.records if r.levelname == "ERROR"]
    assert any(f"user={b}" in r.getMessage() for r in errors)


def test_one_time_out_then_a_finished_pickup_resets_the_count():
    a, b, c = _three_owners()
    calls = {"n": 0}

    def b_slow_once_per_two(u):
        if u.pk == b:
            calls["n"] += 1
            if calls["n"] in (1, 3):
                raise SoftTimeLimitExceeded()
        return []

    with patch(
        "apps.garden_calendar.tasks.process_user_outbox",
        side_effect=b_slow_once_per_two,
    ):
        with pytest.raises(SoftTimeLimitExceeded):
            sweep_my_plants_actions()  # a, b times out (1)
        sweep_my_plants_actions()  # b finishes, c
        with pytest.raises(SoftTimeLimitExceeded):
            sweep_my_plants_actions()  # a, b times out (1 again, not 2)
    assert cache.get(OUTBOX_SWEEP_CURSOR_KEY) == a


def test_outbox_lock_outlives_the_sweeps_hard_time_limit():
    assert OUTBOX_LOCK_SECONDS >= OUTBOX_SWEEP_TIME_LIMIT


def test_sweep_stopped_by_an_outage_resumes_at_the_failed_owner():
    a, b, c = _three_owners()
    seen = []

    def down_at_b(u):
        seen.append(u.pk)
        if u.pk == b:
            raise OutboxUnavailable("down")
        return []

    with patch("apps.garden_calendar.tasks.process_user_outbox", side_effect=down_at_b):
        assert sweep_my_plants_actions() == 1
    seen.clear()
    with patch(
        "apps.garden_calendar.tasks.process_user_outbox",
        side_effect=lambda u: seen.append(u.pk) or [],
    ):
        sweep_my_plants_actions()
    assert seen == [b, c]


# ------------------------------------ owners with only an undecided scan


def test_sweep_picks_up_keep_scan_for_user_with_only_an_undecided_scan():
    newcomer = _user("sweep-new", "uid-new")
    job = ScanJob.objects.create(
        user=newcomer,
        mode="identify",
        status="done",
        decision="undecided",
        result={"plant_name": "Monty", "scientific_name": "Monstera"},
        local_date=timezone.now().date(),
        finished_at=timezone.now(),
    )
    doc = _doc(
        "keep-1",
        {
            "type": "keep_scan",
            "payload": {"scan": str(job.uuid)},
            "client_ts": timezone.now(),
        },
    )
    with patch(CLIENT_PATH, return_value=_client([doc])):
        assert sweep_my_plants_actions() == 1
    job.refresh_from_db()
    assert job.decision == "kept"
    doc.reference.delete.assert_called_once()


# ------------------------------- one user's API error does not stop the sweep


@pytest.mark.parametrize(
    "exc",
    [
        NotFound("users/uid-api-a/my_plants_actions missing"),
        InvalidArgument("users/uid-api-a/my_plants_actions bad"),
        FailedPrecondition("users/uid-api-a/my_plants_actions index"),
    ],
    ids=["not-found", "invalid-argument", "failed-precondition"],
)
def test_sweep_goes_on_after_one_users_api_error(exc, caplog):
    _plant(_user("api-a", "uid-api-a"))
    _plant(_user("api-b", "uid-api-b"))
    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = [exc, iter([])]
    with patch(CLIENT_PATH, return_value=client):
        assert sweep_my_plants_actions() == 1
    assert stream.return_value.stream.call_count == 2
    assert "uid-api-a" not in caplog.text


@pytest.mark.parametrize(
    "exc",
    [
        ServiceUnavailable("down"),
        RetryError("gave up", cause=ServiceUnavailable("down")),
        RefreshError("offline"),
        DeadlineExceeded("slow"),
        InternalServerError("500"),
        GatewayTimeout("504"),
        ResourceExhausted("quota"),
        TooManyRequests("429"),
        Unauthenticated("401"),
        # The Admin SDK bypasses security rules: a denial is project-wide.
        PermissionDenied("403"),
    ],
    ids=[
        "service-unavailable",
        "retry-error",
        "auth-refresh-error",
        "deadline-exceeded",
        "internal",
        "gateway-timeout",
        "resource-exhausted",
        "too-many-requests",
        "unauthenticated",
        "permission-denied",
    ],
)
def test_sweep_stops_when_firestore_is_down(exc):
    _plant(_user("down-a", "uid-down-a"))
    _plant(_user("down-b", "uid-down-b"))
    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = exc
    with patch(CLIENT_PATH, return_value=client):
        assert sweep_my_plants_actions() == 0
    assert stream.return_value.stream.call_count == 1


def test_flush_endpoint_503_on_a_per_user_api_error(api):
    client = _client([])
    stream = client.collection.return_value.document.return_value.collection
    stream.return_value.stream.side_effect = NotFound("gone")
    with patch(CLIENT_PATH, return_value=client):
        response = api.post(FLUSH_URL)
    assert response.status_code == 503
