"""Keyset pagination over a full, unique ordering.

DRF's CursorPagination keys its position on the first ordering field only and
steps through ties by offset. Many events start at the same time, so here the
cursor carries the last row's value for every ordering field, its id last. A
trimmed copy of the forum package's TopicCursorPagination.
"""

import binascii
import datetime
import json
from base64 import b64decode, b64encode

from django.core.exceptions import ValidationError
from django.db.models import Q
from rest_framework.exceptions import NotFound
from rest_framework.pagination import CursorPagination
from rest_framework.utils.urls import remove_query_param, replace_query_param


class KeysetPagination(CursorPagination):
    """The view names the order in ``cursor_ordering``: ``id``, or a sort field
    and then ``id``, all in one direction, none nullable."""

    page_size = 20

    def paginate_queryset(self, queryset, request, view=None):
        self.request = request
        self.base_url = request.build_absolute_uri()
        self.ordering = tuple(view.cursor_ordering)
        names = [entry.lstrip("-") for entry in self.ordering]
        fields = [queryset.model._meta.get_field(name) for name in names]
        reverse, position = self._read_cursor(request, fields)

        # Walking back reads the rows in the opposite order.
        descending = self.ordering[0].startswith("-") != reverse
        queryset = queryset.order_by(
            *(f"-{name}" if descending else name for name in names)
        )
        if position is not None:
            past = "lt" if descending else "gt"
            *earlier, (tie, pk) = zip(names, position)
            after = Q(**{f"{tie}__{past}": pk})
            for name, value in reversed(earlier):
                after = Q(**{f"{name}__{past}": value}) | Q(**{name: value}) & after
            queryset = queryset.filter(after)
        # One extra row tells whether another page follows in this direction.
        rows = list(queryset[: self.page_size + 1])
        has_more = len(rows) > self.page_size
        self.page = rows[: self.page_size]
        if reverse:
            self.page.reverse()
            self.has_previous = has_more
            self.has_next = position is not None
        else:
            self.has_next = has_more
            self.has_previous = position is not None
        self._names = names
        return self.page

    def get_next_link(self):
        if not self.has_next:
            return None
        if not self.page:
            # Nothing lies before a backward position: start over.
            return remove_query_param(self.base_url, self.cursor_query_param)
        return self._link(reverse=False, row=self.page[-1])

    def get_previous_link(self):
        if not self.has_previous:
            return None
        # With nothing after a forward position, the way back is the last page.
        return self._link(reverse=True, row=self.page[0] if self.page else None)

    def _link(self, *, reverse, row):
        tokens: dict = {"o": list(self.ordering)}
        if reverse:
            tokens["r"] = 1
        if row is not None:
            values = (getattr(row, name) for name in self._names)
            tokens["p"] = [
                value.isoformat() if isinstance(value, datetime.datetime) else value
                for value in values
            ]
        encoded = b64encode(json.dumps(tokens).encode("ascii")).decode("ascii")
        return replace_query_param(self.base_url, self.cursor_query_param, encoded)

    def _read_cursor(self, request, fields):
        """``(walking back, position or None)``; 404 for anything else."""
        encoded = request.query_params.get(self.cursor_query_param)
        if encoded is None:
            return False, None
        try:
            tokens = json.loads(b64decode(encoded.encode("ascii"), validate=True))
            # Another list's cursor would page by the wrong key.
            if not isinstance(tokens, dict) or tokens.get("o") != list(self.ordering):
                raise ValueError("cursor ordering mismatch")
            reverse = tokens.get("r", 0)
            if reverse not in (0, 1):
                raise ValueError("bad direction")
            position = tokens.get("p")
            if position is not None:
                if not isinstance(position, list) or len(position) != len(fields):
                    raise ValueError("bad position")
                position = [
                    self._load(field, value) for field, value in zip(fields, position)
                ]
        except (
            TypeError,
            ValueError,
            OverflowError,  # json's Infinity, a date pushed past year 9999
            RecursionError,  # deeply nested JSON
            binascii.Error,
            ValidationError,
        ) as exc:
            raise NotFound(self.invalid_cursor_message) from exc
        return bool(reverse), position

    @staticmethod
    def _load(field, value):
        if value is None or isinstance(value, (dict, list)):
            raise ValueError("bad position value")
        parsed = field.to_python(value)
        if parsed is None:
            raise ValueError("unparseable position value")
        if isinstance(parsed, datetime.datetime):
            if parsed.tzinfo is None:
                raise ValueError("no offset")
            # PostgreSQL takes a narrower range of offsets than Python does.
            parsed = parsed.astimezone(datetime.timezone.utc)
        # An id past the column's range would be a database error.
        field.run_validators(parsed)
        return parsed


class DatePagination(KeysetPagination):
    page_size = 20


class AttendeePagination(KeysetPagination):
    page_size = 50
