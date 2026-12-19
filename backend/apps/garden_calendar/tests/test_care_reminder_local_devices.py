"""My Plants slice 3: a phone that schedules care reminders locally gets no
server care push for the tasks it already covers.

``care_tokens_for_users`` narrows ``device_tokens_for_users`` for the care
sweep only; forum pushes keep every device.
"""

from datetime import date, timedelta
from unittest.mock import MagicMock, patch

from apps.core.models import PushDevice
from apps.core.notification_ops import Outcome
from apps.core.push_devices import (
    care_tokens_for_users,
    device_tokens_for_users,
    register_device,
)
from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from wagtail_forum.models import ForumProfile

from ..models import CareTask, Plant
from ..tasks import _push_to_owners, send_due_care_task_reminders

User = get_user_model()


def _task_dict(task_type, scheduled_date, updated_at=None):
    return {
        "task_type": task_type,
        "scheduled_date": scheduled_date,
        # Before the device's last report unless a test says otherwise.
        "updated_at": updated_at or timezone.now() - timedelta(days=1),
    }


class CareTokensTest(TestCase):
    def setUp(self):
        self.alice = User.objects.create_user(username="alice", email="a@x.com")
        self.now = timezone.now()
        self.until = self.now + timedelta(days=14)
        register_device(
            self.alice,
            "local-phone",
            "install-phone",
            "ios",
            local_care_until=self.until,
        )
        register_device(self.alice, "plain-tablet", "install-tablet", "android")

    def _care(self, tasks):
        return care_tokens_for_users([self.alice.pk], {self.alice.pk: tasks}).get(
            self.alice.pk
        )

    def test_care_tokens_exclude_device_covering_all_tasks(self):
        tokens = self._care([_task_dict("watering", self.now)])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_cover_fertilizing_too_and_the_boundary(self):
        tokens = self._care(
            [
                _task_dict("watering", self.now),
                _task_dict("fertilizing", self.until),
            ]
        )

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_keep_device_for_task_past_horizon(self):
        tokens = self._care([_task_dict("watering", self.until + timedelta(minutes=1))])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_keep_device_for_other_task_type(self):
        tokens = self._care([_task_dict("pruning", self.now)])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_keep_device_when_any_task_is_uncovered(self):
        tokens = self._care(
            [_task_dict("watering", self.now), _task_dict("pruning", self.now)]
        )

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_exclude_legacy_duplicate_of_local_device(self):
        profile = ForumProfile.for_user(self.alice)
        profile.fcm_token = "local-phone"
        profile.save(update_fields=["fcm_token"])

        tokens = self._care([_task_dict("watering", self.now)])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_keep_legacy_token_of_another_device(self):
        profile = ForumProfile.for_user(self.alice)
        profile.fcm_token = "legacy-only"
        profile.save(update_fields=["fcm_token"])

        tokens = self._care([_task_dict("watering", self.now)])

        self.assertEqual(sorted(tokens), ["legacy-only", "plain-tablet"])

    def test_care_tokens_keep_device_for_task_changed_after_its_report(self):
        synced_at = PushDevice.objects.get(token="local-phone").local_care_synced_at

        tokens = self._care(
            [
                _task_dict(
                    "watering",
                    self.now,
                    updated_at=synced_at + timedelta(seconds=1),
                )
            ]
        )

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_skip_device_for_task_changed_before_its_report(self):
        synced_at = PushDevice.objects.get(token="local-phone").local_care_synced_at

        tokens = self._care([_task_dict("watering", self.now, updated_at=synced_at)])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_never_skip_a_device_without_synced_at(self):
        PushDevice.objects.filter(token="local-phone").update(local_care_synced_at=None)

        tokens = self._care([_task_dict("watering", self.now)])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_forum_tokens_unchanged(self):
        tokens = device_tokens_for_users([self.alice.pk])

        self.assertEqual(sorted(tokens[self.alice.pk]), ["local-phone", "plain-tablet"])

    def test_an_owner_with_only_covered_devices_is_absent(self):
        PushDevice.objects.filter(token="plain-tablet").delete()

        self.assertIsNone(self._care([_task_dict("watering", self.now)]))


class CareSweepLocalDeviceTest(TestCase):
    def setUp(self):
        self.alice = User.objects.create_user(username="alice", email="a@x.com")
        self.plant = Plant.objects.create(
            owner=self.alice, common_name="Monstera", planted_date=date(2026, 1, 1)
        )
        self.now = timezone.now()
        register_device(self.alice, "local-phone", "install-phone", "ios")
        # The phone reported after every task in these tests was created.
        PushDevice.objects.filter(token="local-phone").update(
            local_care_until=self.now + timedelta(days=14),
            local_care_synced_at=self.now + timedelta(hours=1),
        )

    def _task(self, task_type="watering"):
        return CareTask.objects.create(
            plant=self.plant,
            created_by=self.alice,
            task_type=task_type,
            title="Water the Monstera",
            scheduled_date=self.now - timedelta(minutes=5),
        )

    def _run(self):
        fcm = MagicMock()
        with patch(
            "apps.core.firebase_config.is_firebase_available", return_value=True
        ), patch("apps.core.firebase_config.get_fcm_client", return_value=fcm):
            send_due_care_task_reminders.run()
        return fcm

    def test_sweep_skips_local_only_owner_without_retry(self):
        task = self._task()

        with patch("apps.garden_calendar.tasks.send_fcm_message") as send:
            fcm = self._run()
            self._run()  # a second sweep must not find it again

        send.assert_not_called()
        fcm.send.assert_not_called()
        task.refresh_from_db()
        self.assertTrue(task.notification_sent)

    def test_sweep_pushes_a_task_edited_after_the_phone_reported(self):
        # Moved to now (e.g. from next week, on the web) after the phone's
        # last report: the phone still holds only the old reminder.
        task = self._task()
        PushDevice.objects.filter(token="local-phone").update(
            local_care_synced_at=task.updated_at
        )
        task.scheduled_date = self.now - timedelta(minutes=1)
        task.save()
        self.assertGreater(
            task.updated_at,
            PushDevice.objects.get(token="local-phone").local_care_synced_at,
        )

        fcm = self._run()

        self.assertEqual(
            [c.kwargs["token"] for c in fcm.Message.call_args_list],
            ["local-phone"],
        )

    def test_sweep_outcome_is_suppressed(self):
        task = self._task()
        by_owner = {
            self.alice.pk: [
                {
                    "uuid": task.uuid,
                    "title": task.title,
                    "scheduled_date": task.scheduled_date,
                    "updated_at": task.updated_at,
                    "plant_id": self.plant.pk,
                    "plant__common_name": "Monstera",
                    "plant__owner_id": self.alice.pk,
                    "task_type": "watering",
                }
            ]
        }
        done, retry_later, outcomes = set(), [], {}

        sent = _push_to_owners(
            MagicMock(), by_owner, done, retry_later, outcomes=outcomes
        )

        self.assertEqual(sent, 0)
        self.assertEqual(outcomes, {self.alice.pk: Outcome.SUPPRESSED})
        self.assertEqual(done, {self.alice.pk})
        self.assertEqual(retry_later, [])

    def test_sweep_still_pushes_a_task_the_phone_does_not_cover(self):
        self._task("pruning")
        register_device(self.alice, "plain-tablet", "install-tablet", "android")

        fcm = self._run()

        self.assertEqual(
            [c.kwargs["token"] for c in fcm.Message.call_args_list],
            ["local-phone", "plain-tablet"],
        )
