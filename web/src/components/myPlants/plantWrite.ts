/**
 * How a panel section runs a write. The panel owns the outcome: on success
 * it reloads the detail and the list; a `MyPlantGone` switches the panel to
 * its gone state; any other failure comes back as the section's own inline
 * message (the section restores its previous value).
 */
/** `message` is empty on success and when the plant turned out gone. */
export type WriteOutcome = { ok: boolean; message: string };

export type RunWrite = (op: () => Promise<unknown>) => Promise<WriteOutcome>;
