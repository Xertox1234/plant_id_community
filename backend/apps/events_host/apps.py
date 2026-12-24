from django.apps import AppConfig

EVENT_NOTICES_UID = "events_host.notices"


class EventsHostAppConfig(AppConfig):
    default_auto_field = "django.db.models.BigAutoField"
    name = "apps.events_host"
    label = "events_host"
    verbose_name = "Events Host Integration"

    def ready(self):
        from wagtail_events.signals import event_changed

        from .notices import on_event_changed

        event_changed.connect(on_event_changed, dispatch_uid=EVENT_NOTICES_UID)
