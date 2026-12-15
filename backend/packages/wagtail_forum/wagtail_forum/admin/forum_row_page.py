"""What the *Permissions* and *Change type* screens of a forum row share."""

from __future__ import annotations

from typing import Any

from django import forms
from django.urls import reverse
from django.utils.translation import gettext as _
from wagtail.admin.views.generic.base import WagtailAdminTemplateMixin

from ..models import Forum


def forum_row_label(forum: Forum, *, with_type: bool = False) -> str:
    """A row named so same-named rows read apart: "Category / Forum", plus
    "(Forum)" when the rows offered mix types (forum audit F70). Callers
    ``select_related("parent")``."""
    label = (
        _("%(category)s / %(name)s")
        % {"category": forum.parent.name, "name": forum.name}
        if forum.parent is not None
        else forum.name
    )
    if with_type:
        label = _("%(label)s (%(type)s)") % {
            "label": label,
            "type": forum.get_forum_type_display(),
        }
    return label


class ForumRowChoiceField(forms.ModelChoiceField):
    """A forum-row select whose options carry ``forum_row_label``."""

    def __init__(self, *args: Any, with_type: bool = False, **kwargs: Any) -> None:
        self.with_type = with_type
        super().__init__(*args, **kwargs)

    def label_from_instance(self, obj: Any) -> str:
        return forum_row_label(obj, with_type=self.with_type)


class ForumRowPageMixin(WagtailAdminTemplateMixin):
    """Home / Categories & forums / the row / this page. The visible heading
    is ``wagtail_forum/admin/forum_row_page.html``."""

    index_url_name: str | None = None
    edit_url_name: str | None = None

    def get_breadcrumbs_items(self) -> list[dict[str, Any]]:
        name = self.get_page_subtitle()
        return [
            *super().get_breadcrumbs_items(),
            {
                "url": reverse(str(self.index_url_name)),
                "label": _("Categories & forums"),
            },
            {
                "url": reverse(str(self.edit_url_name), args=(self.object.pk,)),
                "label": name,
            },
            {"url": "", "label": self.get_page_title(), "sublabel": name},
        ]
