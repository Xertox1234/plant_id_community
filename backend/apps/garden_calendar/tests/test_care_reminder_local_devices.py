"""My Plants slice 3: a phone that holds a local reminder for a care task
gets no server care push for it.

The phone reports, per device, the reminders it holds as claims: a task uuid
and the ``scheduled_date`` it was scheduled for. ``care_tokens_for_users``
narrows ``device_tokens_for_users`` for the care sweep only: a device is
left out only when its claims match every task of the push exactly. Anything
else (a reschedule, a second pending task, a garden-bed plant, a task the
phone never saw) is pushed. Forum pushes keep every device.

A claim holds the push back only until ``CARE_LOCAL_REMINDER_GRACE`` after
the task's ``scheduled_date``: the phone's alarm may never have fired (a
force-stopped app, a deep-sleeping phone). Until then the sweep un-claims the
task so it looks again; after it, a task still pending is pushed once.
"""

import uuid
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

from ..constants import (
    CARE_LOCAL_REMINDER_GRACE,
    CARE_REMINDER_LOOKBACK_HOURS,
    CARE_REMINDER_SWEEP_INTERVAL_MINUTES,
)
from ..models import CareTask, GardenBed, Plant
from ..tasks import _push_to_owners, send_due_care_task_reminders

User = get_user_model()


def _task_dict(task_uuid, scheduled_date, task_type="watering"):
    return {
        "uuid": task_uuid,
        "task_type": task_type,
        "scheduled_date": scheduled_date,
    }


def _claim(task_uuid, scheduled_date):
    return {"task_uuid": task_uuid, "scheduled_date": scheduled_date}


class CareTokensTest(TestCase):
    def setUp(self):
        self.alice = User.objects.create_user(username="alice", email="a@x.com")
        # Microseconds on purpose: the claim must match the stored instant.
        self.due = timezone.now().replace(microsecond=123456)
        self.task = uuid.uuid4()
        register_device(
            self.alice,
            "local-phone",
            "install-phone",
            "ios",
            local_care_claims=[_claim(self.task, self.due)],
        )
        register_device(self.alice, "plain-tablet", "install-tablet", "android")

    def _care(self, tasks):
        return care_tokens_for_users([self.alice.pk], {self.alice.pk: tasks}).get(
            self.alice.pk
        )

    def test_care_tokens_skip_a_device_whose_claim_matches(self):
        tokens = self._care([_task_dict(self.task, self.due)])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_match_the_instant_not_the_string(self):
        # The phone reports in UTC; the task's datetime may carry any zone.
        other_zone = self.due.astimezone(timezone.get_fixed_timezone(-420))

        tokens = self._care([_task_dict(self.task, other_zone)])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_push_a_rescheduled_task(self):
        # Same task, moved (from the web, another device): no matching claim.
        tokens = self._care([_task_dict(self.task, self.due + timedelta(hours=1))])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_push_a_second_pending_task_of_the_same_type(self):
        tokens = self._care(
            [
                _task_dict(self.task, self.due),
                _task_dict(uuid.uuid4(), self.due, task_type="watering"),
            ]
        )

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_push_a_task_of_any_type_that_is_claimed(self):
        # No task-type rule any more: only the claim decides.
        tokens = self._care([_task_dict(self.task, self.due, task_type="pruning")])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_push_to_a_device_without_claims(self):
        PushDevice.objects.filter(token="local-phone").update(local_care_claims=[])

        tokens = self._care([_task_dict(self.task, self.due)])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_ignore_a_malformed_stored_claim(self):
        PushDevice.objects.filter(token="local-phone").update(
            local_care_claims=[{"task_uuid": "x"}, "junk", None]
        )

        tokens = self._care([_task_dict(self.task, self.due)])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_care_tokens_exclude_legacy_duplicate_of_a_claiming_device(self):
        profile = ForumProfile.for_user(self.alice)
        profile.fcm_token = "local-phone"
        profile.save(update_fields=["fcm_token"])

        tokens = self._care([_task_dict(self.task, self.due)])

        self.assertEqual(tokens, ["plain-tablet"])

    def test_care_tokens_keep_legacy_token_of_another_device(self):
        profile = ForumProfile.for_user(self.alice)
        profile.fcm_token = "legacy-only"
        profile.save(update_fields=["fcm_token"])

        tokens = self._care([_task_dict(self.task, self.due)])

        self.assertEqual(sorted(tokens), ["legacy-only", "plain-tablet"])

    def test_care_tokens_log_nothing_when_no_task_is_covered(self):
        with self.assertNoLogs("apps.core.push_devices", level="INFO"):
            tokens = self._care([_task_dict(uuid.uuid4(), self.due)])

        self.assertEqual(sorted(tokens), ["local-phone", "plain-tablet"])

    def test_forum_tokens_unchanged(self):
        tokens = device_tokens_for_users([self.alice.pk])

        self.assertEqual(sorted(tokens[self.alice.pk]), ["local-phone", "plain-tablet"])

    def test_an_owner_whose_every_device_claims_the_task_is_absent(self):
        PushDevice.objects.filter(token="plain-tablet").delete()

        with self.assertLogs("apps.core.push_devices", level="INFO") as logs:
            self.assertIsNone(self._care([_task_dict(self.task, self.due)]))

        self.assertTrue(
            any("[CARE_PUSH]" in line and " 1 " in line for line in logs.output),
            logs.output,
        )


class CareSweepLocalDeviceTest(TestCase):
    def setUp(self):
        self.alice = User.objects.create_user(username="alice", email="a@x.com")
        self.plant = Plant.objects.create(
            owner=self.alice, common_name="Monstera", planted_date=date(2026, 1, 1)
        )
        self.now = timezone.now()
        register_device(self.alice, "local-phone", "install-phone", "ios")

    def _task(self, task_type="watering", plant=None, ago=timedelta(minutes=5)):
        return CareTask.objects.create(
            plant=plant or self.plant,
            created_by=self.alice,
            task_type=task_type,
            title="Water the Monstera",
            scheduled_date=self.now - ago,
        )

    def _claim_on_phone(self, *tasks):
        register_device(
            self.alice,
            "local-phone",
            "install-phone",
            "ios",
            local_care_claims=[_claim(t.uuid, t.scheduled_date) for t in tasks],
        )

    def _run(self):
        fcm = MagicMock()
        with patch(
            "apps.core.firebase_config.is_firebase_available", return_value=True
        ), patch("apps.core.firebase_config.get_fcm_client", return_value=fcm):
            send_due_care_task_reminders.run()
        return fcm

    def _sent_to(self, fcm):
        return [c.kwargs["token"] for c in fcm.Message.call_args_list]

    def test_sweep_holds_a_claimed_task_and_looks_again(self):
        # Inside the grace the phone's own alarm is trusted: no push, and
        # the task is un-claimed so a later sweep re-examines it.
        task = self._task()
        self._claim_on_phone(task)

        with patch("apps.garden_calendar.tasks.send_fcm_message") as send:
            self._run()
            self._run()

        send.assert_not_called()
        task.refresh_from_db()
        self.assertFalse(task.notification_sent)

    def test_sweep_pushes_a_claimed_task_still_pending_after_the_grace(self):
        # The phone said it would remind, but the task is still pending well
        # after its time: its alarm may never have fired. Push once.
        task = self._task(ago=CARE_LOCAL_REMINDER_GRACE + timedelta(minutes=1))
        self._claim_on_phone(task)

        fcm = self._run()
        again = self._run()

        self.assertEqual(self._sent_to(fcm), ["local-phone"])
        self.assertEqual(self._sent_to(again), [])
        task.refresh_from_db()
        self.assertTrue(task.notification_sent)

    def test_the_grace_outlasts_the_alarm_and_ends_inside_the_lookback(self):
        # The phone's alarm is 9:00 local on the due date (careReminderHour
        # in care_reminder_scheduler.dart): up to 9 h after scheduled_date,
        # 10 h across a DST change. The grace must outlast that, and end at
        # least two sweeps before the lookback drops the task.
        self.assertGreater(CARE_LOCAL_REMINDER_GRACE, timedelta(hours=10))
        self.assertLessEqual(
            CARE_LOCAL_REMINDER_GRACE
            + 2 * timedelta(minutes=CARE_REMINDER_SWEEP_INTERVAL_MINUTES),
            timedelta(hours=CARE_REMINDER_LOOKBACK_HOURS),
        )

    def test_sweep_pushes_a_task_rescheduled_after_the_claim(self):
        task = self._task()
        self._claim_on_phone(task)
        task.scheduled_date = self.now - timedelta(minutes=1)
        task.save()

        fcm = self._run()

        self.assertEqual(self._sent_to(fcm), ["local-phone"])

    def test_sweep_pushes_a_second_pending_task_of_the_same_type(self):
        claimed = self._task()
        self._task()  # never in the mirror's next_tasks, so never claimed
        self._claim_on_phone(claimed)

        fcm = self._run()

        self.assertEqual(self._sent_to(fcm), ["local-phone"])

    def test_sweep_pushes_a_garden_bed_plant_task(self):
        bed = GardenBed.objects.create(owner=self.alice, name="Bed")
        bed_plant = Plant.objects.create(
            owner=self.alice,
            common_name="Tomato",
            planted_date=date(2026, 1, 1),
            garden_bed=bed,
        )
        self._claim_on_phone(self._task(plant=self.plant))
        CareTask.objects.filter(plant=self.plant).update(completed=True)
        self._task(plant=bed_plant)

        fcm = self._run()

        self.assertEqual(self._sent_to(fcm), ["local-phone"])

    def test_sweep_pushes_to_a_device_without_claims(self):
        self._task()

        fcm = self._run()

        self.assertEqual(self._sent_to(fcm), ["local-phone"])

    def test_sweep_pushes_only_the_unclaimed_device(self):
        task = self._task()
        self._claim_on_phone(task)
        register_device(self.alice, "plain-tablet", "install-tablet", "android")

        fcm = self._run()

        self.assertEqual(self._sent_to(fcm), ["plain-tablet"])

    def test_sweep_payload_carries_the_task_type(self):
        self._task("pruning")

        fcm = self._run()

        data = fcm.Message.call_args.kwargs["data"]
        self.assertEqual(data["task_type"], "pruning")

    def test_sweep_payload_says_a_plant_in_no_bed_is_a_my_plants_plant(self):
        self._task()

        fcm = self._run()

        self.assertEqual(fcm.Message.call_args.kwargs["data"]["my_plants"], "1")

    def test_sweep_payload_says_a_garden_bed_plant_is_not(self):
        bed = GardenBed.objects.create(owner=self.alice, name="Bed")
        bed_plant = Plant.objects.create(
            owner=self.alice,
            common_name="Tomato",
            planted_date=date(2026, 1, 1),
            garden_bed=bed,
        )
        self._task(plant=bed_plant)

        fcm = self._run()

        self.assertEqual(fcm.Message.call_args.kwargs["data"]["my_plants"], "0")

    def test_sweep_logs_the_tasks_covered_locally(self):
        task = self._task()
        self._claim_on_phone(task)

        with self.assertLogs("apps.core.push_devices", level="INFO") as logs:
            self._run()

        self.assertTrue(
            any("[CARE_PUSH]" in line and " 1 " in line for line in logs.output),
            logs.output,
        )

    def test_sweep_outcome_is_suppressed(self):
        task = self._task()
        self._claim_on_phone(task)
        by_owner = {
            self.alice.pk: [
                {
                    "uuid": task.uuid,
                    "title": task.title,
                    "scheduled_date": task.scheduled_date,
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
