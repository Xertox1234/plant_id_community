"""Named limits for the forum package (backend convention: no magic numbers)."""

# The board contributors rail (api/contributors.py, F104) caches its
# viewer-independent ranking per board. Bump the version when the cached row
# shape changes, so a deploy never reads rows the old code wrote.
BOARD_CONTRIBUTORS_CACHE_VERSION = 1
# Ranked rows cached beyond BOARD_CONTRIBUTORS_LIMIT, so a viewer who blocked
# or muted some of the top posters (or a member deactivated while the ranking
# is cached) still gets a full rail from the cached ranking. When more of the
# cached rows than this drop out and the cached ranking was cut at its cap,
# the view runs the exact per-viewer query instead (the pre-cache GROUP BY).
BOARD_CONTRIBUTORS_CACHE_HEADROOM = 20

# Retries for the slug auto-dedup loop on topic create (services/topics.py).
MAX_SLUG_ATTEMPTS = 5
