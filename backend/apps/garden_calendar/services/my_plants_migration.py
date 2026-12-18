"""One-time migration of a user's older plants into My Plants.

Sources: the phone's Firestore ``users/{uid}/identified_plants`` docs and the
web ``UserPlant`` rows. Each becomes a My Plants ``Plant`` unless a plant with
the same name and species (``dedup_key``) already exists. Existing plants win,
then phone plants, then web plants, so a Garden plant's hand-set schedule is
kept. Plants in a garden bed are listed (hidden from My Plants), never touched.
Nothing is deleted and photos are not copied. A second run creates nothing for
the plants the first run made while they are still in My Plants; a plant the
owner removed since is not a duplicate any more, so its web or unlinked phone
source is created again (a scan-linked one is not re-created).

``plan_user`` only reads; ``apply_plan`` writes. The management command
``migrate_my_plants`` prints the plan and runs it unless ``--dry-run``.
"""

from __future__ import annotations

import logging
import re
import uuid
from dataclasses import dataclass, field
from typing import Any, Literal

from apps.core.firebase_config import get_firestore_client
from apps.plant_identification.models import PlantSpecies, UserPlant
from apps.plant_identification.scan_models import ScanJob
from django.db import transaction
from django.utils import timezone
from google.api_core.exceptions import GoogleAPIError
from google.auth.exceptions import GoogleAuthError

from ..constants import IDENTIFIED_PLANTS_COLLECTION, MY_PLANTS_NAME_MAX_LENGTH
from ..mirror_signals import schedule_mirror_rebuild
from ..models import Plant
from .my_plants import my_plants_queryset, plant_from_kept_scan, seed_schedule

logger = logging.getLogger(__name__)

# A cultivar in single or curly quotes: 'Marble Queen' or ‘Marble Queen’.
_CULTIVAR = re.compile(r"[‘'][^‘’']*[’']")
_SPACE = re.compile(r"\s+")


@dataclass
class Candidate:
    """A plant found in an old source, not yet in My Plants."""

    source: Literal["firestore", "user_plant"]
    source_id: str
    common_name: str
    scientific_name: str
    notes: str
    scan_id: str | None
    # The old record had a photo; photos are not copied, the output says so.
    had_image: bool = False
    # A scan link: the phone doc's own name (the plant is named from the scan).
    doc_name: str = ""
    # A scan link whose species does not exist yet: keeping it creates the
    # species and queues a billed AI care profile, as keeping a scan does.
    new_species: bool = False

    @property
    def label(self) -> str:
        kind = "phone plant" if self.source == "firestore" else "web plant"
        return f"{kind} {self.common_name}"


@dataclass
class MigrationPlan:
    create: list[Candidate] = field(default_factory=list)
    link_scan: list[Candidate] = field(default_factory=list)
    # (the candidate, the plant it duplicates, e.g. "existing Golden Pothos")
    merge_skip: list[tuple[Candidate, str]] = field(default_factory=list)
    hidden_bed: list[Plant] = field(default_factory=list)
    # One line per record that could not be migrated and why.
    skipped: list[str] = field(default_factory=list)
    firestore_read: bool = False
    # Why the Firestore plants were not read, when they were not.
    firestore_note: str = ""
    # Casefolded scientific names a scan link will create (one profile each).
    new_species: set[str] = field(default_factory=set)


def _clip(value: Any) -> str:
    return str(value or "").strip()[:MY_PLANTS_NAME_MAX_LENGTH]


def _norm(value: str) -> str:
    return _SPACE.sub(" ", value.casefold()).strip()


def dedup_key(common_name: str, scientific_name: str) -> tuple[str, str]:
    """The same plant, ignoring case, spacing and a quoted cultivar."""
    return _norm(common_name), _norm(_CULTIVAR.sub(" ", scientific_name))


def _scan_uuid(doc_id: str) -> uuid.UUID | None:
    try:
        return uuid.UUID(str(doc_id))
    except ValueError:
        return None


def _firestore_docs(user: Any, plan: MigrationPlan) -> list[Any]:
    """The user's ``identified_plants`` docs; ``[]`` with a note when unread."""
    if not user.firebase_uid:
        plan.firestore_note = "no phone account (no firebase_uid)"
        return []
    client = get_firestore_client()
    if client is None:
        plan.firestore_note = "Firestore client unavailable"
        return []
    try:
        docs = list(
            client.collection("users")
            .document(user.firebase_uid)
            .collection(IDENTIFIED_PLANTS_COLLECTION)
            .stream()
        )
    except (GoogleAPIError, GoogleAuthError) as exc:
        logger.warning(
            "[MY_PLANTS] migration could not read Firestore (user=%s): %s",
            user.pk,
            type(exc).__name__,
        )
        plan.firestore_note = f"Firestore call failed ({type(exc).__name__})"
        return []
    plan.firestore_read = True
    return docs


def _plan_firestore(
    user: Any, plan: MigrationPlan, taken: dict[tuple[str, str], str]
) -> None:
    for doc in _firestore_docs(user, plan):
        data = doc.to_dict() or {}
        name, scientific = _clip(data.get("name")), _clip(data.get("scientificName"))
        if not name and not scientific:
            plan.skipped.append(f"phone plant {doc.id}: no name or scientific name")
            continue
        scan_uuid = _scan_uuid(doc.id)
        candidate = Candidate(
            source="firestore",
            source_id=str(doc.id),
            common_name=name or scientific,
            scientific_name=scientific,
            notes="",  # the AI description is not the owner's own note
            scan_id=str(scan_uuid) if scan_uuid else None,
            had_image=bool(data.get("imageUrl")),
        )
        job = (
            ScanJob.objects.filter(user=user, uuid=scan_uuid)
            .select_related("plant")
            .first()
            if scan_uuid
            else None
        )
        linked = job.plant if job is not None else None
        if linked is not None:
            # Already a plant (an earlier run, or kept in the app since): its
            # name may differ from the doc's, so match on the scan, not the key.
            if linked.is_active:
                plan.merge_skip.append((candidate, f"existing {linked.common_name}"))
            else:
                plan.skipped.append(
                    f"{candidate.label}: its plant was removed, not re-created"
                )
            continue
        doc_key = dedup_key(candidate.common_name, candidate.scientific_name)
        # The statuses keep_scan accepts: a degraded scan still named the plant.
        if (
            job is not None
            and job.decision == "kept"
            and job.status in ("done", "degraded")
        ):
            _plan_link(plan, taken, candidate, job, doc_key)
            continue
        if doc_key in taken:
            plan.merge_skip.append((candidate, taken[doc_key]))
            continue
        taken[doc_key] = candidate.label
        candidate.scan_id = None
        plan.create.append(candidate)


def _plan_link(
    plan: MigrationPlan,
    taken: dict[tuple[str, str], str],
    candidate: Candidate,
    job: ScanJob,
    doc_key: tuple[str, str],
) -> None:
    """A doc with a kept scan. ``plant_from_kept_scan`` names the plant from
    the scan's result, so that name is what is matched and printed; a match
    leaves the scan unlinked."""
    result = job.result or {}
    scientific = _clip(result.get("scientific_name"))
    common = _clip(result.get("plant_name")) or scientific or "My plant"
    candidate.doc_name = candidate.common_name
    candidate.common_name, candidate.scientific_name = common, scientific
    key = dedup_key(common, scientific)
    if key in taken:
        plan.merge_skip.append((candidate, taken[key]))
        return
    taken[key] = candidate.label
    taken.setdefault(doc_key, candidate.label)
    if scientific:
        folded = scientific.casefold()
        exists = PlantSpecies.objects.filter(
            scientific_name__iexact=scientific
        ).exists()
        if not exists and folded not in plan.new_species:
            candidate.new_species = True
            plan.new_species.add(folded)
    plan.link_scan.append(candidate)


def _plan_user_plants(
    user: Any, plan: MigrationPlan, taken: dict[tuple[str, str], str]
) -> None:
    rows = UserPlant.objects.filter(user=user).select_related("species").order_by("pk")
    for row in rows:
        species = row.species
        common_names = species.common_names_list if species else []
        scientific = _clip(species.scientific_name if species else "")
        common = _clip(row.nickname) or _clip(common_names[0] if common_names else "")
        common = common or scientific
        if not common:
            plan.skipped.append(f"web plant {row.pk}: no name or species")
            continue
        candidate = Candidate(
            source="user_plant",
            source_id=str(row.pk),
            common_name=common,
            scientific_name=scientific,
            notes=row.notes or "",
            scan_id=None,
            had_image=bool(row.image),
        )
        if not row.is_alive:
            plan.skipped.append(f"{candidate.label}: not alive — skipped")
            continue
        key = dedup_key(common, scientific)
        if key in taken:
            plan.merge_skip.append((candidate, taken[key]))
            continue
        taken[key] = candidate.label
        plan.create.append(candidate)


def plan_user(user: Any) -> MigrationPlan:
    """What the migration would do for one user. Reads only."""
    plan = MigrationPlan()
    taken: dict[tuple[str, str], str] = {}
    for plant in my_plants_queryset(user).order_by("pk"):
        key = dedup_key(_clip(plant.common_name), _clip(plant.scientific_name))
        taken.setdefault(key, f"existing {plant.common_name}")
    _plan_firestore(user, plan, taken)
    _plan_user_plants(user, plan, taken)
    plan.hidden_bed = list(
        Plant.objects.filter(
            owner=user, is_active=True, garden_bed__isnull=False
        ).order_by("pk")
    )
    return plan


def _create_plant(user: Any, candidate: Candidate) -> Plant:
    species = None
    if candidate.scientific_name:
        # The lookup plant_from_kept_scan uses; a migration creates no species
        # (and so queues no AI care profile): an unknown one gets the default.
        species = PlantSpecies.objects.filter(
            scientific_name__iexact=candidate.scientific_name
        ).first()
    plant = Plant.objects.create(
        owner=user,
        common_name=candidate.common_name,
        scientific_name=candidate.scientific_name,
        plant_species=species,
        notes=candidate.notes,
        planted_date=timezone.localdate(),
    )
    seed_schedule(plant)
    return plant


def apply_plan(user: Any, plan: MigrationPlan) -> dict[str, int]:
    """Carry out the plan for one user, in one transaction. Deletes nothing."""
    with transaction.atomic():
        for candidate in plan.link_scan:
            job = ScanJob.objects.get(user=user, uuid=str(candidate.scan_id))
            plant_from_kept_scan(job)
        for candidate in plan.create:
            _create_plant(user, candidate)
        schedule_mirror_rebuild(user.id)
    counts = {
        "created": len(plan.create),
        "linked": len(plan.link_scan),
        "merged": len(plan.merge_skip),
        "hidden": len(plan.hidden_bed),
    }
    logger.info(
        "[MY_PLANTS] migration applied (user=%s): %s created, %s linked, "
        "%s merged, %s hidden",
        user.pk,
        counts["created"],
        counts["linked"],
        counts["merged"],
        counts["hidden"],
    )
    return counts
