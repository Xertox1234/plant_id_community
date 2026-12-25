import { useCallback, useEffect, useState } from 'react';
import { refreshSession } from '../services/authService';
import { fetchCategories } from '../services/forumService';
import { logger } from '../utils/logger';
import type { Category, Forum } from '../types/forum';

/** A forum with its category's name, to tell apart two that share a name. */
export type PostableForum = Forum & { category_name: string };

const postable = (categories: Category[]): PostableForum[] =>
  categories.flatMap((category) =>
    category.forums
      .filter((f) => f.capabilities?.can_post && !f.is_closed && !f.is_locked)
      .map((f) => ({ ...f, category_name: category.name }))
  );

/**
 * The forums the signed-in member may start a thread in, in the forum index's
 * order; null until they have loaded. Read from `categories/`: the flat board
 * list says nothing of what the viewer may do.
 *
 * With an expired access cookie it answers as to a guest, who may post nowhere. So
 * an empty list counts only once the session has been renewed; until then the
 * forums have `failed` to load.
 */
export function usePostableForums(enabled: boolean): {
  forums: PostableForum[] | null;
  failed: boolean;
  retry: () => void;
} {
  const [forums, setForums] = useState<PostableForum[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    if (!enabled) return;
    let ignore = false;
    const load = async () => {
      try {
        let found = postable(await fetchCategories());
        if (ignore) return;
        if (!found.length) {
          const isRenewed = (await refreshSession()) === 'ok';
          if (ignore) return;
          if (!isRenewed) {
            setFailed(true);
            return;
          }
          found = postable(await fetchCategories());
          if (ignore) return;
        }
        setForums(found);
        setFailed(false);
      } catch (error) {
        if (ignore) return;
        logger.error('Error loading the forums to post in', {
          component: 'usePostableForums',
          error,
        });
        setFailed(true);
      }
    };
    void load();
    return () => {
      ignore = true;
      setFailed(false);
    };
  }, [enabled, attempt]);

  const retry = useCallback(() => {
    setFailed(false);
    setAttempt((n) => n + 1);
  }, []);

  return { forums, failed, retry };
}
