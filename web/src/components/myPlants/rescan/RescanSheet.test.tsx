import { describe, it, expect, vi, beforeAll, beforeEach } from 'vitest';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { useRef } from 'react';
import RescanSheet from './RescanSheet';
import { useModalFocus } from '../../../hooks/useModalFocus';
import { ScanPhotoRejected, ScanRefused } from '../../../services/scanJobService';
import { MyPlantsWriteError } from '../../../services/myPlantsService';
import { ScanPhotoUnreadable } from '../../../utils/scanPhoto';
import type { RescanState } from '../../../services/rescanTracker';
import type { ScanAllowance, ScanJob } from '../../../types/scans';

// A fake tracker store: the test drives its state; the sheet reads it via useRescan.
// `mockReset: true` wipes vi.fn implementations before each test, so they are set in beforeEach.
const tr = vi.hoisted(() => {
  let state: unknown = { phase: 'idle' };
  const listeners = new Set<() => void>();
  const set = (next: unknown) => {
    state = next;
    listeners.forEach((l) => l());
  };
  return {
    set,
    tracker: {
      getState: () => state,
      subscribe: (l: () => void) => {
        listeners.add(l);
        return () => {
          listeners.delete(l);
        };
      },
      start: vi.fn(),
      retry: vi.fn(),
      cancel: vi.fn(),
      wait: vi.fn(),
      decided: vi.fn(),
      forget: vi.fn(),
      heldPhotos: vi.fn(),
      onFinish: vi.fn(),
    },
  };
});
vi.mock('../../../services/rescanTracker', () => ({ rescanTracker: tr.tracker }));

const scans = vi.hoisted(() => ({ allowance: vi.fn(), get: vi.fn() }));
vi.mock('../../../services/scanJobService', async () => {
  const actual = await vi.importActual<typeof import('../../../services/scanJobService')>(
    '../../../services/scanJobService'
  );
  return { ...actual, scanJobService: scans };
});

const plants = vi.hoisted(() => ({ keepScan: vi.fn(), dismissScan: vi.fn() }));
vi.mock('../../../services/myPlantsService', async () => {
  const actual = await vi.importActual<typeof import('../../../services/myPlantsService')>(
    '../../../services/myPlantsService'
  );
  return { ...actual, myPlantsService: plants };
});

const photo = vi.hoisted(() => ({ prepareScanPhoto: vi.fn() }));
vi.mock('../../../utils/scanPhoto', async () => {
  const actual = await vi.importActual<typeof import('../../../utils/scanPhoto')>(
    '../../../utils/scanPhoto'
  );
  return { ...actual, prepareScanPhoto: photo.prepareScanPhoto };
});

beforeAll(() => {
  const url = URL as unknown as Record<string, unknown>;
  url.createObjectURL = () => 'blob:preview';
  url.revokeObjectURL = () => {};
});

const ALLOWANCE: ScanAllowance = {
  is_premium: false,
  diagnose: { remaining: 1, limit: 1 },
  resets_at: '2026-12-20T08:00:00Z',
  plant_id_available: true,
  slow_after_seconds: 30,
  premium_diagnose_limit: 3,
};

function job(over: Partial<ScanJob> = {}): ScanJob {
  return {
    id: 'scan-1',
    mode: 'diagnose',
    status: 'done',
    charged_as: 'diagnose',
    result: {
      plant_name: 'Test fern',
      scientific_name: 'Filix testus',
      diagnosis: { state: 'found', name: 'Leaf spot', probability: 0.8, description: null },
    },
    cover_photo: null,
    created_at: '2026-12-19T10:00:00Z',
    decision: 'undecided',
    plant: { uuid: 'p-1', is_active: true },
    ...over,
  };
}

const PREPARED = new Blob(['jpeg'], { type: 'image/jpeg' });
const file = (name = 'leaf.png') => new File(['png'], name, { type: 'image/png' });

const props = {
  onClose: vi.fn(),
  onDecided: vi.fn(),
  onGone: vi.fn(),
};

/** Renders the sheet and lets its on-open reads (allowance, decision) settle. */
async function renderSheet() {
  const view = render(
    <RescanSheet
      plantUuid="p-1"
      plantName="Test fern"
      onClose={props.onClose}
      onDecided={props.onDecided}
      onGone={props.onGone}
    />
  );
  await act(async () => {});
  return view;
}

const setState = (s: RescanState) => act(() => tr.set(s));
const checkButton = () => screen.getByRole('button', { name: /^Check$/ });

beforeEach(() => {
  tr.set({ phase: 'idle' });
  tr.tracker.start.mockResolvedValue(undefined);
  tr.tracker.retry.mockResolvedValue(undefined);
  tr.tracker.cancel.mockResolvedValue(undefined);
  tr.tracker.heldPhotos.mockReturnValue({});
  tr.tracker.forget.mockImplementation(() => tr.set({ phase: 'idle' }));
  tr.tracker.decided.mockImplementation(() => tr.set({ phase: 'idle' }));
  scans.allowance.mockResolvedValue(ALLOWANCE);
  scans.get.mockResolvedValue(job());
  plants.keepScan.mockResolvedValue({});
  plants.dismissScan.mockResolvedValue({});
  photo.prepareScanPhoto.mockResolvedValue(PREPARED);
});

describe('RescanSheet', () => {
  it('is a labelled modal dialog', async () => {
    await renderSheet();
    const dialog = screen.getByRole('dialog', { name: 'Re-scanning Test fern' });
    expect(dialog).toHaveAttribute('aria-modal', 'true');
    expect(await screen.findByText('1 check left today')).toBeInTheDocument();
  });

  it('Check is disabled until a Problem photo is chosen', async () => {
    const user = userEvent;
    await renderSheet();
    await screen.findByText('1 check left today');
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');
    await user.click(checkButton());
    expect(tr.tracker.start).not.toHaveBeenCalled();

    await user.upload(screen.getByLabelText('Add Leaf photo'), file());
    await waitFor(() => expect(photo.prepareScanPhoto).toHaveBeenCalledTimes(1));
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');

    await user.upload(screen.getByLabelText('Add Problem photo'), file('problem.png'));
    await waitFor(() => expect(checkButton()).toHaveAttribute('aria-disabled', 'false'));
    expect(screen.getByRole('button', { name: 'Remove Problem photo' })).toBeInTheDocument();
  });

  it('Check stays disabled while a photo is being prepared', async () => {
    const user = userEvent;
    let resolve: (b: Blob) => void = () => {};
    photo.prepareScanPhoto.mockReturnValueOnce(new Promise<Blob>((r) => (resolve = r)));
    await renderSheet();
    await screen.findByText('1 check left today');
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');
    await act(async () => resolve(PREPARED));
    expect(checkButton()).toHaveAttribute('aria-disabled', 'false');
  });

  it('choosing an unreadable photo shows the message on that slot', async () => {
    const user = userEvent;
    photo.prepareScanPhoto.mockRejectedValueOnce(new ScanPhotoUnreadable());
    await renderSheet();
    await user.upload(screen.getByLabelText('Add Leaf photo'), file('odd.heic'));
    const message = await screen.findByText("This photo can't be read. Try a JPEG or PNG.");
    expect(screen.getByLabelText('Add Leaf photo')).toHaveAccessibleDescription(
      message.textContent ?? ''
    );
  });

  it('Check starts the tracker with the prepared photos', async () => {
    const user = userEvent;
    await renderSheet();
    await screen.findByText('1 check left today');
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await waitFor(() => expect(checkButton()).toHaveAttribute('aria-disabled', 'false'));
    await user.click(checkButton());
    expect(tr.tracker.start).toHaveBeenCalledWith('p-1', { problem: PREPARED }, 30);
  });

  it('removing a photo empties the slot', async () => {
    const user = userEvent;
    await renderSheet();
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await user.click(await screen.findByRole('button', { name: 'Remove Problem photo' }));
    expect(screen.getByLabelText('Add Problem photo')).toBeInTheDocument();
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');
  });

  it('refused allowance disables Check and shows the copy', async () => {
    const user = userEvent;
    scans.allowance.mockResolvedValue({ ...ALLOWANCE, diagnose: { remaining: 0, limit: 1 } });
    await renderSheet();
    expect(await screen.findByText(/No checks left today · Go premium for 3/)).toBeInTheDocument();
    // The slots stay usable (owner-approved comp); only Check is off.
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await screen.findByRole('button', { name: 'Remove Problem photo' });
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');
    await user.click(checkButton());
    expect(tr.tracker.start).not.toHaveBeenCalled();
  });

  it('Plant.id busy refuses with its own copy', async () => {
    scans.allowance.mockResolvedValue({ ...ALLOWANCE, plant_id_available: false });
    await renderSheet();
    expect(
      await screen.findByText('Plant checks are busy right now, try again later')
    ).toBeInTheDocument();
  });

  it('a refused create shows the refusal copy', async () => {
    await renderSheet();
    await screen.findByText('1 check left today');
    setState({ phase: 'refused', plantUuid: 'p-1', refusal: new ScanRefused('plant_id_busy') });
    expect(
      screen.getByText('Plant checks are busy right now, try again later')
    ).toBeInTheDocument();
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');
  });

  it('uploading shows the status and a progress bar, and locks the slots', async () => {
    await renderSheet();
    setState({ phase: 'uploading', plantUuid: 'p-1', progress: 0.4 });
    expect(screen.getByRole('status')).toHaveTextContent('Uploading…');
    expect(screen.getByRole('progressbar')).toHaveAttribute('aria-valuenow', '40');
    expect(screen.getByLabelText('Add Problem photo')).toBeDisabled();
  });

  it('checking shows the live status, and Wait/Cancel when slow', async () => {
    const user = userEvent;
    await renderSheet();
    setState({
      phase: 'checking',
      plantUuid: 'p-1',
      job: job({ status: 'processing' }),
      slow: false,
    });
    expect(screen.getByRole('status')).toHaveTextContent('Checking your plant…');
    expect(screen.getByRole('status')).toHaveAttribute('aria-live', 'polite');
    expect(screen.queryByRole('button', { name: 'Wait' })).not.toBeInTheDocument();

    setState({
      phase: 'checking',
      plantUuid: 'p-1',
      job: job({ status: 'processing' }),
      slow: true,
    });
    expect(screen.getByText('This scan is taking a little longer than usual.')).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Wait' }));
    expect(tr.tracker.wait).toHaveBeenCalled();
    await user.click(screen.getByRole('button', { name: 'Cancel' }));
    expect(tr.tracker.cancel).toHaveBeenCalled();
  });

  it('Cancel failure shows "Couldn\'t cancel the check. Try again."', async () => {
    const user = userEvent;
    tr.tracker.cancel.mockRejectedValue(new Error('offline'));
    await renderSheet();
    setState({
      phase: 'checking',
      plantUuid: 'p-1',
      job: job({ status: 'processing' }),
      slow: true,
    });
    await user.click(screen.getByRole('button', { name: 'Cancel' }));
    expect(await screen.findByText("Couldn't cancel the check. Try again.")).toBeInTheDocument();
  });

  it('result shows the verdict and Keep calls keepScan then onDecided', async () => {
    const user = userEvent;
    tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
    await renderSheet();
    expect(screen.getByText('Health check')).toBeInTheDocument();
    expect(screen.getByText('Leaf spot')).toBeInTheDocument();
    expect(screen.getByText("Keep adds it to Test fern's health over time.")).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Try again' })).not.toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Keep' }));
    await waitFor(() => expect(props.onDecided).toHaveBeenCalled());
    expect(plants.keepScan).toHaveBeenCalledWith('scan-1');
    expect(tr.tracker.decided).toHaveBeenCalled();
    expect(plants.keepScan.mock.invocationCallOrder[0]).toBeLessThan(
      tr.tracker.decided.mock.invocationCallOrder[0]
    );
    expect(tr.tracker.decided.mock.invocationCallOrder[0]).toBeLessThan(
      props.onDecided.mock.invocationCallOrder[0]
    );
  });

  it('a healthy result reads "Looks healthy"', async () => {
    tr.set({
      phase: 'finished',
      plantUuid: 'p-1',
      job: job({
        result: {
          plant_name: 'Test fern',
          scientific_name: 'Filix testus',
          diagnosis: { state: 'healthy', name: null, probability: null, description: null },
        },
      }),
      canRetry: false,
    });
    await renderSheet();
    expect(screen.getByText('Looks healthy')).toBeInTheDocument();
  });

  it('a degraded result offers Try again when the photos are held', async () => {
    const user = userEvent;
    tr.set({
      phase: 'finished',
      plantUuid: 'p-1',
      job: job({ status: 'degraded' }),
      canRetry: true,
    });
    await renderSheet();
    expect(screen.getByText("Health check didn't run")).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Try again' }));
    expect(tr.tracker.retry).toHaveBeenCalled();
  });

  it('Dismiss calls dismissScan then onDecided', async () => {
    const user = userEvent;
    tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
    await renderSheet();
    await user.click(screen.getByRole('button', { name: 'Dismiss' }));
    await waitFor(() => expect(props.onDecided).toHaveBeenCalled());
    expect(plants.dismissScan).toHaveBeenCalledWith('scan-1');
    expect(plants.keepScan).not.toHaveBeenCalled();
    expect(tr.tracker.decided).toHaveBeenCalled();
  });

  it('a Keep failure keeps the result and shows the message', async () => {
    const user = userEvent;
    plants.keepScan.mockRejectedValue(
      new MyPlantsWriteError('offline', 'Check your connection and try again.')
    );
    tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
    await renderSheet();
    await user.click(screen.getByRole('button', { name: 'Keep' }));
    expect(await screen.findByText('Check your connection and try again.')).toBeInTheDocument();
    expect(screen.getByText('Leaf spot')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Keep' })).toBeEnabled();
    expect(tr.tracker.decided).not.toHaveBeenCalled();
    expect(props.onDecided).not.toHaveBeenCalled();
  });

  it('a failed check shows the copy with Try again', async () => {
    const user = userEvent;
    await renderSheet();
    setState({
      phase: 'failed',
      plantUuid: 'p-1',
      job: job({ status: 'failed' }),
      canRetry: true,
      error: null,
    });
    expect(screen.getByText("We couldn't check your plant")).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: 'Try again' }));
    expect(tr.tracker.retry).toHaveBeenCalled();
  });

  it('Change photos leaves a retryable failure for the photo step, keeping its photos', async () => {
    const user = userEvent;
    tr.tracker.heldPhotos.mockReturnValue({ problem: PREPARED });
    tr.set({
      phase: 'failed',
      plantUuid: 'p-1',
      job: job({ status: 'failed' }),
      canRetry: true,
      error: null,
    });
    await renderSheet();
    await user.click(screen.getByRole('button', { name: 'Change photos' }));
    expect(tr.tracker.forget).toHaveBeenCalled();
    expect(screen.queryByText("We couldn't check your plant")).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Remove Problem photo' })).toBeInTheDocument();
    expect(checkButton()).toHaveAttribute('aria-disabled', 'false');
  });

  it('a failed create shows "Couldn\'t start the check. Try again."', async () => {
    await renderSheet();
    setState({
      phase: 'failed',
      plantUuid: 'p-1',
      job: null,
      canRetry: true,
      error: new MyPlantsWriteError('rate_limited', 'Too many changes. Try again in a minute.'),
    });
    expect(screen.getByText("Couldn't start the check. Try again.")).toBeInTheDocument();
    expect(screen.queryByText(/Too many changes/)).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Try again' })).toBeInTheDocument();
  });

  it('a rejected photo shows the server message on its slot', async () => {
    const user = userEvent;
    await renderSheet();
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await screen.findByRole('button', { name: 'Remove Problem photo' });
    tr.tracker.heldPhotos.mockReturnValue({ problem: PREPARED });
    setState({
      phase: 'failed',
      plantUuid: 'p-1',
      job: null,
      canRetry: true,
      error: new ScanPhotoRejected({ problem: 'Upload a valid image.' }),
    });
    expect(screen.getByText('Upload a valid image.')).toBeInTheDocument();
  });

  it('Escape closes the sheet, not the panel', async () => {
    const user = userEvent;
    const panelClose = vi.fn();
    function Panel() {
      const ref = useRef<HTMLDivElement>(null);
      useModalFocus(true, ref, panelClose);
      return (
        <div ref={ref} role="dialog" aria-modal="true" aria-label="Panel">
          <button type="button" data-autofocus>
            Panel close
          </button>
          <RescanSheet
            plantUuid="p-1"
            plantName="Test fern"
            onClose={props.onClose}
            onDecided={props.onDecided}
            onGone={props.onGone}
          />
        </div>
      );
    }
    render(<Panel />);
    await act(async () => {});
    await screen.findByText('1 check left today');
    await user.keyboard('{Escape}');
    expect(props.onClose).toHaveBeenCalledTimes(1);
    expect(panelClose).not.toHaveBeenCalled();
  });

  it('the close button closes the sheet', async () => {
    const user = userEvent;
    await renderSheet();
    const dialog = screen.getByRole('dialog', { name: 'Re-scanning Test fern' });
    await user.click(within(dialog).getByRole('button', { name: 'Close' }));
    expect(props.onClose).toHaveBeenCalled();
  });

  it('gone calls onGone', async () => {
    await renderSheet();
    setState({ phase: 'gone', plantUuid: 'p-1' });
    expect(props.onGone).toHaveBeenCalled();
  });

  it("another plant's running scan shows the busy copy and no Keep", async () => {
    tr.set({
      phase: 'checking',
      plantUuid: 'p-2',
      job: job({ status: 'processing', plant: { uuid: 'p-2', is_active: true } }),
      slow: false,
    });
    await renderSheet();
    expect(
      screen.getByText("Another scan is still running. Try again when it's done.")
    ).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Keep' })).not.toBeInTheDocument();
    expect(checkButton()).toHaveAttribute('aria-disabled', 'true');
  });

  it("another plant's retryable failure does not block this sheet", async () => {
    const user = userEvent;
    tr.set({
      phase: 'failed',
      plantUuid: 'p-2',
      job: job({ status: 'failed' }),
      canRetry: true,
      error: null,
    });
    await renderSheet();
    expect(
      screen.queryByText("Another scan is still running. Try again when it's done.")
    ).not.toBeInTheDocument();
    expect(screen.queryByText("We couldn't check your plant")).not.toBeInTheDocument();
    expect(screen.getByText('1 check left today')).toBeInTheDocument();
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await waitFor(() => expect(checkButton()).toHaveAttribute('aria-disabled', 'false'));
    await user.click(checkButton());
    expect(tr.tracker.start).toHaveBeenCalledWith('p-1', { problem: PREPARED }, 30);
  });

  it("another plant's undecided result does not block this sheet", async () => {
    tr.set({
      phase: 'finished',
      plantUuid: 'p-2',
      job: job({ plant: { uuid: 'p-2', is_active: true } }),
      canRetry: false,
    });
    await renderSheet();
    expect(
      screen.queryByText("Another scan is still running. Try again when it's done.")
    ).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Keep' })).not.toBeInTheDocument();
    expect(screen.getByText('1 check left today')).toBeInTheDocument();
    await userEvent.upload(screen.getByLabelText('Add Problem photo'), file());
    await waitFor(() => expect(checkButton()).toHaveAttribute('aria-disabled', 'false'));
  });

  it("a phone's first scan (no plant) is another scan too, and chosen photos stay", async () => {
    const user = userEvent;
    await renderSheet();
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await screen.findByRole('button', { name: 'Remove Problem photo' });
    setState({ phase: 'checking', plantUuid: null, job: job({ plant: null }), slow: false });
    expect(
      screen.getByText("Another scan is still running. Try again when it's done.")
    ).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Remove Problem photo' })).toBeInTheDocument();
  });

  it('reopening after closing undecided shows the result again', async () => {
    tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
    const first = await renderSheet();
    first.unmount();
    expect(tr.tracker.forget).not.toHaveBeenCalled();
    await renderSheet();
    await waitFor(() => expect(scans.get).toHaveBeenCalledWith('scan-1'));
    expect(screen.getByText('Leaf spot')).toBeInTheDocument();
    expect(tr.tracker.forget).not.toHaveBeenCalled();
  });

  it('opening when the finished scan was decided elsewhere starts fresh', async () => {
    scans.get.mockResolvedValue(job({ decision: 'kept' }));
    tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
    await renderSheet();
    await waitFor(() => expect(tr.tracker.forget).toHaveBeenCalledWith('scan-1'));
    expect(screen.queryByText('Leaf spot')).not.toBeInTheDocument();
    expect(screen.getByLabelText('Add Problem photo')).toBeInTheDocument();
  });

  it('opening or closing on a refused state forgets it', async () => {
    tr.set({ phase: 'refused', plantUuid: 'p-1', refusal: new ScanRefused('plant_id_busy') });
    const view = await renderSheet();
    expect(tr.tracker.forget).toHaveBeenCalledTimes(1);
    setState({ phase: 'refused', plantUuid: 'p-1', refusal: new ScanRefused('plant_id_busy') });
    view.unmount();
    expect(tr.tracker.forget).toHaveBeenCalledTimes(2);
  });

  it('keeps its photos through a cancel', async () => {
    const user = userEvent;
    await renderSheet();
    await user.upload(screen.getByLabelText('Add Problem photo'), file());
    await screen.findByRole('button', { name: 'Remove Problem photo' });
    setState({
      phase: 'checking',
      plantUuid: 'p-1',
      job: job({ status: 'processing' }),
      slow: true,
    });
    setState({ phase: 'idle' });
    expect(screen.getByRole('button', { name: 'Remove Problem photo' })).toBeInTheDocument();
  });

  it("reopening on this plant's rejected photos starts the slots from them", async () => {
    tr.tracker.heldPhotos.mockReturnValue({ problem: PREPARED });
    tr.set({
      phase: 'failed',
      plantUuid: 'p-1',
      job: null,
      canRetry: true,
      error: new ScanPhotoRejected({ problem: 'Upload a valid image.' }),
    });
    await renderSheet();
    expect(screen.getByRole('button', { name: 'Remove Problem photo' })).toBeInTheDocument();
    expect(screen.getByText('Upload a valid image.')).toBeInTheDocument();
  });

  it("never pre-fills the slots with another plant's held photos", async () => {
    tr.tracker.heldPhotos.mockReturnValue({ problem: PREPARED });
    tr.set({ phase: 'failed', plantUuid: 'p-2', job: job(), canRetry: true, error: null });
    await renderSheet();
    expect(screen.getByLabelText('Add Problem photo')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Remove Problem photo' })).not.toBeInTheDocument();
  });

  it('does not take held photos on an idle open (a cancel cannot say whose they are)', async () => {
    tr.tracker.heldPhotos.mockReturnValue({ problem: PREPARED });
    await renderSheet();
    expect(screen.getByLabelText('Add Problem photo')).toBeInTheDocument();
  });

  it('Tab stays inside the sheet', async () => {
    const user = userEvent;
    await renderSheet();
    await screen.findByText('1 check left today');
    const dialog = screen.getByRole('dialog', { name: 'Re-scanning Test fern' });
    expect(within(dialog).getByRole('button', { name: 'Close' })).toHaveFocus();
    for (let i = 0; i < 8; i += 1) {
      await user.tab();
      expect(dialog.contains(document.activeElement)).toBe(true);
    }
    fireEvent.keyDown(document, { key: 'Tab', shiftKey: true });
    expect(dialog.contains(document.activeElement)).toBe(true);
  });
  describe('focus and announcements', () => {
    const dialogEl = () => screen.getByRole('dialog', { name: 'Re-scanning Test fern' });

    it('keeps focus inside the dialog after Check unmounts its own button', async () => {
      const user = userEvent;
      await renderSheet();
      await screen.findByText('1 check left today');
      await user.upload(screen.getByLabelText('Add Problem photo'), file());
      await waitFor(() => expect(checkButton()).toHaveAttribute('aria-disabled', 'false'));
      await user.click(checkButton());
      expect(checkButton()).toHaveFocus();
      setState({ phase: 'uploading', plantUuid: 'p-1', progress: 0 });
      expect(dialogEl().contains(document.activeElement)).toBe(true);
      expect(document.activeElement).not.toBe(document.body);
    });

    it('keeps focus inside the dialog when Cancel unmounts', async () => {
      const user = userEvent;
      await renderSheet();
      setState({
        phase: 'checking',
        plantUuid: 'p-1',
        job: job({ status: 'processing' }),
        slow: true,
      });
      await user.click(screen.getByRole('button', { name: 'Cancel' }));
      setState({ phase: 'idle' });
      expect(dialogEl().contains(document.activeElement)).toBe(true);
    });

    it('keeps focus inside the dialog when Try again unmounts', async () => {
      const user = userEvent;
      await renderSheet();
      setState({
        phase: 'failed',
        plantUuid: 'p-1',
        job: job({ status: 'failed' }),
        canRetry: true,
        error: null,
      });
      await user.click(screen.getByRole('button', { name: 'Try again' }));
      setState({
        phase: 'checking',
        plantUuid: 'p-1',
        job: job({ status: 'processing' }),
        slow: false,
      });
      expect(dialogEl().contains(document.activeElement)).toBe(true);
    });

    it('announces the verdict in a role=status region', async () => {
      await renderSheet();
      setState({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
      expect(within(dialogEl()).getByRole('status')).toHaveTextContent('Leaf spot');
    });

    it('one live region persists across uploading and checking, its text changing', async () => {
      await renderSheet();
      setState({ phase: 'uploading', plantUuid: 'p-1', progress: 0.2 });
      const region = screen.getByRole('status');
      expect(region).toHaveTextContent('Uploading…');
      setState({
        phase: 'checking',
        plantUuid: 'p-1',
        job: job({ status: 'processing' }),
        slow: false,
      });
      expect(region.isConnected).toBe(true);
      expect(screen.getByRole('status')).toBe(region);
      expect(region).toHaveTextContent('Checking your plant…');
      setState({
        phase: 'checking',
        plantUuid: 'p-1',
        job: job({ status: 'processing' }),
        slow: true,
      });
      expect(screen.getByRole('status')).toBe(region);
    });

    it('a refusal after Check is in a live region', async () => {
      await renderSheet();
      await screen.findByText('1 check left today');
      setState({ phase: 'refused', plantUuid: 'p-1', refusal: new ScanRefused('plant_id_busy') });
      const text = screen.getByText('Plant checks are busy right now, try again later');
      expect(text.closest('[role="status"], [role="alert"]')).not.toBeNull();
    });

    it('a failed create after Check is announced as an alert', async () => {
      await renderSheet();
      setState({
        phase: 'failed',
        plantUuid: 'p-1',
        job: null,
        canRetry: true,
        error: new Error('x'),
      });
      // failedHard shows the failure body; its text is in an alert.
      const text = screen.getByText("Couldn't start the check. Try again.");
      expect(text.closest('[role="alert"]')).not.toBeNull();
    });
  });

  describe('finding follow-ups', () => {
    it('a finished scan whose refresh answers 404 is forgotten', async () => {
      scans.get.mockRejectedValue(new MyPlantsWriteError('invalid', 'Not found', 404));
      tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
      await renderSheet();
      await waitFor(() => expect(tr.tracker.forget).toHaveBeenCalledWith('scan-1'));
    });

    it('a finished scan whose refresh fails offline is kept', async () => {
      scans.get.mockRejectedValue(new MyPlantsWriteError('offline', 'Offline'));
      tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
      await renderSheet();
      expect(tr.tracker.forget).not.toHaveBeenCalled();
      expect(screen.getByText('Leaf spot')).toBeInTheDocument();
    });

    it('Keep tells the tracker which scan was decided', async () => {
      const user = userEvent;
      tr.set({ phase: 'finished', plantUuid: 'p-1', job: job(), canRetry: false });
      await renderSheet();
      await user.click(screen.getByRole('button', { name: 'Keep' }));
      await waitFor(() => expect(tr.tracker.decided).toHaveBeenCalledWith('scan-1'));
    });
  });
});
