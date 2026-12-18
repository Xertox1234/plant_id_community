"""Generate a species' care profile once, with AI, under a shared budget.

The profile is the starting schedule every My Plants plant of that species
inherits. It is generated at most once per species (a profile row existing is
the "done" marker) and every provider call is charged against
``CARE_PROFILE_BUDGET_*``: peeked before the call, consumed only after the
call returned (the forum summary pattern).
"""

from __future__ import annotations

import json
import logging
import re
from typing import Any

from apps.blog.services.ai_rate_limiter import AIRateLimiter
from apps.blog.wagtail_ai_v3_integration import generate_ai_text
from celery.exceptions import SoftTimeLimitExceeded
from django.core.cache import cache
from django.db import IntegrityError, transaction

from .. import constants
from ..care_profile_models import SpeciesCareProfile
from ..models import PlantSpecies

logger = logging.getLogger(__name__)


class CareProfileProviderError(Exception):
    """The AI provider call itself failed (retryable)."""


class CareProfileApplyError(Exception):
    """Pushing a saved profile onto the plants failed (retryable: the profile
    row stands, so the retry skips the AI call and only re-applies)."""


_FENCE_RE = re.compile(r"^```(?:json)?\s*(.*?)\s*```$", re.DOTALL | re.IGNORECASE)


def _int_or_none(value: Any) -> int | None:
    # bool is an int subclass; True is not a day count.
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return value if isinstance(value, int) else None


def parse_care_profile(text: str) -> dict | None:
    """Parse the model's reply into profile fields, or None if unusable."""
    if not text or not text.strip():
        return None
    body = text.strip()
    fenced = _FENCE_RE.match(body)
    if fenced:
        body = fenced.group(1)
    try:
        data = json.loads(body)
    except (ValueError, TypeError):
        return None
    if not isinstance(data, dict):
        return None

    watering = _int_or_none(data.get("watering_days"))
    water_lo, water_hi = constants.WATERING_DAYS_RANGE
    if watering is None or not water_lo <= watering <= water_hi:
        return None

    fertilizing = None
    if data.get("fertilizing_days") is not None:
        fertilizing = _int_or_none(data.get("fertilizing_days"))
        feed_lo, feed_hi = constants.FERTILIZING_DAYS_RANGE
        if fertilizing is None or not feed_lo <= fertilizing <= feed_hi:
            return None

    def humidity(key: str) -> int | None:
        value = _int_or_none(data.get(key))
        return None if value is None else max(0, min(100, value))

    def temp(key: str) -> int | None:
        value = _int_or_none(data.get(key))
        t_lo, t_hi = constants.CARE_PROFILE_TEMP_RANGE_C
        return value if value is not None and t_lo <= value <= t_hi else None

    temp_min, temp_max = temp("temp_min_c"), temp("temp_max_c")
    if temp_min is not None and temp_max is not None and temp_min > temp_max:
        temp_min = temp_max = None
    hum_min, hum_max = humidity("humidity_min"), humidity("humidity_max")
    if hum_min is not None and hum_max is not None and hum_min > hum_max:
        hum_min = hum_max = None

    light = data.get("light")
    return {
        "watering_days": watering,
        "fertilizing_days": fertilizing,
        "light": (
            light.strip()[: constants.CARE_PROFILE_LIGHT_MAX_CHARS]
            if isinstance(light, str)
            else ""
        ),
        "temp_min_c": temp_min,
        "temp_max_c": temp_max,
        "humidity_min": hum_min,
        "humidity_max": hum_max,
    }


_CONTROL_RE = re.compile(r"[\x00-\x1f\x7f-\x9f]")


def _prompt_safe(text: str) -> str:
    """One line: control characters and newlines become spaces, runs collapse."""
    return " ".join(_CONTROL_RE.sub(" ", text).split())


def _species_label(species: PlantSpecies) -> str:
    first_common = _prompt_safe((species.common_names or "").split(",")[0])
    first_common = first_common[: constants.CARE_PROFILE_COMMON_NAME_MAX].strip()
    scientific = _prompt_safe(species.scientific_name or "")
    if first_common:
        return f"{scientific} ({first_common})"
    return scientific


def _apply(species: PlantSpecies) -> None:
    # Imported here: garden_calendar already imports plant_identification.
    from apps.garden_calendar.services.my_plants import apply_profile_to_plants

    try:
        apply_profile_to_plants(species)
    except SoftTimeLimitExceeded:
        raise
    except Exception as exc:
        raise CareProfileApplyError(type(exc).__name__) from exc


def ensure_care_profile(species_id: int) -> None:
    """Create the species' care profile if missing and the budget allows,
    then push it onto the species' plants.

    A profile that already exists skips the AI call and the budget and is
    only applied again (apply is idempotent), so a retry after an apply
    failure costs nothing. One generation per species at a time: a second
    caller finding the per-species cache lock held returns without a call.
    Provider and apply failures raise (the Celery task retries them); a reply
    we cannot parse is logged and dropped without a retry. A Celery soft time
    limit is never wrapped.
    """
    species = PlantSpecies.objects.filter(pk=species_id).first()
    if species is None:
        return
    if SpeciesCareProfile.objects.filter(species_id=species_id).exists():
        _apply(species)
        return

    lock_key = constants.CARE_PROFILE_LOCK_KEY.format(species_id=species_id)
    if not cache.add(lock_key, 1, constants.CARE_PROFILE_LOCK_TIMEOUT):
        logger.info(
            "[PERF] care profile for species %s already being generated", species_id
        )
        return
    try:
        if not _generate(species):
            return
    finally:
        cache.delete(lock_key)
    _apply(species)


def _generate(species: PlantSpecies) -> bool:
    """One provider call and the profile row; True when a profile now exists."""
    if SpeciesCareProfile.objects.filter(species=species).exists():
        # Another worker finished between our first check and the lock.
        return True
    if not AIRateLimiter.peek_budget(
        constants.CARE_PROFILE_BUDGET_CACHE_KEY, constants.CARE_PROFILE_BUDGET_LIMIT
    ):
        logger.info(
            "[PERF] care profile skipped for species %s: AI budget exhausted",
            species.id,
        )
        return False

    prompt = constants.CARE_PROFILE_PROMPT_TEMPLATE.format(
        name=_species_label(species),
        water_min=constants.WATERING_DAYS_RANGE[0],
        water_max=constants.WATERING_DAYS_RANGE[1],
        feed_min=constants.FERTILIZING_DAYS_RANGE[0],
        feed_max=constants.FERTILIZING_DAYS_RANGE[1],
    )
    try:
        text = generate_ai_text(prompt, alias=constants.CARE_PROFILE_ALIAS)
    except SoftTimeLimitExceeded:
        raise
    except Exception as exc:
        raise CareProfileProviderError(str(exc)) from exc

    # The call returned, so it was billed whether or not the reply is usable.
    AIRateLimiter.consume_budget(
        constants.CARE_PROFILE_BUDGET_CACHE_KEY, constants.CARE_PROFILE_BUDGET_LIMIT
    )

    parsed = parse_care_profile(text)
    if parsed is None:
        logger.error(
            "[ERROR] care profile for species %s: unparseable AI reply", species.id
        )
        return False

    try:
        # Its own transaction, committed before apply runs: an apply failure
        # must not roll the profile back, or the retry would bill again.
        with transaction.atomic():
            SpeciesCareProfile.objects.create(species=species, source="ai", **parsed)
    except IntegrityError:
        # A racing task created it first; theirs stands.
        pass
    return True
