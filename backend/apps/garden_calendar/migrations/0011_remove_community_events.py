"""Drop the old community events; ``wagtail_events`` replaced them.

Production held no rows when this was written (owner check, 2026-12-26). It
refuses to run if either table has one, so nothing is ever lost silently.
"""

from django.db import migrations


def refuse_if_rows(apps, schema_editor):
    events = apps.get_model("garden_calendar", "CommunityEvent").objects.count()
    attendees = apps.get_model("garden_calendar", "EventAttendee").objects.count()
    if events or attendees:
        raise RuntimeError(
            f"Not removing the old community events: {events} events and "
            f"{attendees} replies are still stored. Delete or move them first."
        )


class Migration(migrations.Migration):
    dependencies = [
        ("garden_calendar", "0010_myplantsaction"),
    ]

    operations = [
        migrations.RunPython(refuse_if_rows, migrations.RunPython.noop),
        migrations.DeleteModel(name="EventAttendee"),
        migrations.DeleteModel(name="CommunityEvent"),
    ]
