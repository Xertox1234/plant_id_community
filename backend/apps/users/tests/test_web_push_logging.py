"""A push endpoint is a credential: whoever has it can push to that browser.
The errors of a failed send quote it, so only their type may be logged."""

from unittest.mock import patch

import pytest
import requests
from apps.users.models import PushSubscription
from apps.users.services import NotificationService
from django.contrib.auth import get_user_model
from pywebpush import WebPushException

ENDPOINT = "https://push.example.com/send/secret-endpoint"


def refused():
    response = requests.Response()
    response.status_code = 503
    return WebPushException(f"Push failed: 503 for {ENDPOINT}", response=response)


@pytest.mark.django_db
@pytest.mark.parametrize(
    "error, logged",
    [
        (refused(), ("WebPushException", "503")),
        (WebPushException(f"no response from {ENDPOINT}"), ("WebPushException",)),
        (requests.ConnectionError(f"cannot reach {ENDPOINT}"), ("ConnectionError",)),
    ],
)
def test_a_failed_send_never_logs_the_endpoint(error, logged, settings, caplog):
    settings.VAPID_PRIVATE_KEY = "priv"  # pragma: allowlist secret
    settings.VAPID_CLAIMS_EMAIL = "ops@example.com"
    subscription = PushSubscription.objects.create(
        user=get_user_model().objects.create_user(username="browser"),
        endpoint=ENDPOINT,
        p256dh_key="p256dh",
        auth_key="auth",  # pragma: allowlist secret
    )
    with patch("apps.users.services.webpush", side_effect=error):
        assert not NotificationService.send_web_push_notification(
            subscription, title="t", body="b"
        )
    assert "secret-endpoint" not in caplog.text
    for text in logged:
        assert text in caplog.text
