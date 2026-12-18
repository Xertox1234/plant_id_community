interface CaseRow {
  term: string;
  detail: string;
  note?: string;
}

/**
 * Hero visual for Home: an illustrative "case file" for one plant, showing
 * what a visit to Houseplant MD produces. Static, labelled as an example, and
 * deliberately free of confidence scores or any figure that could read as a
 * product claim.
 */
const ROWS: CaseRow[] = [
  { term: 'Brought in for', detail: 'Yellowing on the lower leaves' },
  { term: 'Identified as', detail: 'Monstera deliciosa', note: 'Swiss cheese plant' },
  { term: 'Second opinion', detail: 'Growers in the forum compare watering notes' },
  { term: 'Aftercare', detail: 'Light, watering and repotting guides' },
];

export default function ExampleCaseCard() {
  return (
    <figure className="home-case canopy-card relative w-full max-w-[26rem] rounded-lg p-4 shadow-[var(--gt-shadow-3)] sm:p-5">
      <div className="flex items-center justify-between gap-3 pb-3">
        <p className="font-display text-body-lg font-semibold text-ink">Case file</p>
        <span className="rounded-pill border border-line-2 px-2.5 py-0.5 text-meta font-medium text-ink-2">
          Example
        </span>
      </div>
      <img
        src="/home/case-monstera.webp"
        alt="A potted monstera by a window, one lower leaf turned yellow with brown tips"
        width={1000}
        height={800}
        className="aspect-[5/4] w-full rounded-md border border-line-2 object-cover"
        fetchPriority="high"
      />
      <dl className="mt-4 divide-y divide-line">
        {ROWS.map((row, i) => (
          <div
            key={row.term}
            className="home-case-row grid grid-cols-[8.5rem_1fr] gap-3 py-2.5"
            style={{ animationDelay: `${260 + i * 110}ms` }}
          >
            <dt className="text-body-sm text-ink-3">{row.term}</dt>
            <dd className="text-body-sm text-ink">
              {row.note ? (
                <>
                  <span className="font-semibold italic">{row.detail}</span>
                  <span className="block text-ink-2">{row.note}</span>
                </>
              ) : (
                row.detail
              )}
            </dd>
          </div>
        ))}
      </dl>
      <figcaption className="sr-only">
        An example of what a visit to Houseplant MD looks like, for one plant.
      </figcaption>
    </figure>
  );
}
