import { useState } from 'react';
import { useLocation, useSearchParams } from 'react-router-dom';
import { useEvent } from './useEvents';

/** The event at `slug` and the date in the URL, for its page and its panel. */
export function useShownEvent(slug: string) {
  const { state } = useLocation();
  const [params, setParams] = useSearchParams();
  const date = params.get('date');
  const { event, gone, error, reload, setEvent } = useEvent(slug, date);
  const [retrying, setRetrying] = useState(false);

  const showDate = (uuid: string) => {
    setParams(
      (prev) => {
        const next = new URLSearchParams(prev);
        next.set('date', uuid);
        return next;
      },
      { replace: true, state }
    );
  };
  const retry = async () => {
    setRetrying(true);
    await reload();
    setRetrying(false);
  };

  return { event, gone, error, date, showDate, setEvent, reload, retry, retrying };
}
