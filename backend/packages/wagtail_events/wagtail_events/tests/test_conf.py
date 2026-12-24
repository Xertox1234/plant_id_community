import pytest
from django.test import override_settings
from wagtail_events import conf


def test_get_setting_reads_django_setting_then_default():
    assert conf.get_setting("CREATE_DAILY_LIMIT") == 10
    with override_settings(WAGTAILEVENTS_CREATE_DAILY_LIMIT=3):
        assert conf.get_setting("CREATE_DAILY_LIMIT") == 3


def test_get_setting_unknown_name_raises_keyerror():
    # Even when a Django setting of that name exists: a typo must not resolve.
    with override_settings(WAGTAILEVENTS_NO_SUCH_NAME=1):
        with pytest.raises(KeyError):
            conf.get_setting("NO_SUCH_NAME")


def test_default_is_copied_not_shared():
    conf.get_setting("IMAGE_ALLOWED_EXTENSIONS").append("exe")
    assert "exe" not in conf.get_setting("IMAGE_ALLOWED_EXTENSIONS")


@pytest.mark.parametrize("unset", [None, ""])
def test_resolve_callable_unset_is_none(unset):
    with override_settings(WAGTAILEVENTS_CAN_CREATE=unset):
        assert conf.resolve_callable("CAN_CREATE") is None


def test_resolve_callable_imports_the_dotted_path():
    with override_settings(WAGTAILEVENTS_CAN_CREATE="operator.truth"):
        resolved = conf.resolve_callable("CAN_CREATE")

    assert resolved is not None and resolved(1) is True
