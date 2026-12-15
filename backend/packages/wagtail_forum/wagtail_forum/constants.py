"""Named limits for the forum package (backend convention: no magic numbers)."""

# How many topics past the last cursor position a board's topic list can page
# through (F101). TopicCursorPagination's orderings start with -is_pinned, and
# DRF's CursorPagination keys its position on the FIRST ordering field, so
# inside the unpinned group it pages by OFFSET from "is_pinned=False". DRF caps
# that offset at `offset_cutoff` (default 1000): past it every `next` link
# decodes to the same capped offset and clients loop forever on one page.
# 10000 raises that wall ten-fold; it costs an OFFSET scan of up to this many
# rows on the deepest page. A stopgap, not the fix — see TopicCursorPagination.
TOPIC_LIST_OFFSET_CUTOFF = 10_000
