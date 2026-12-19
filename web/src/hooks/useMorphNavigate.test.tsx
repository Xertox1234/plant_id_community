import { describe, it, expect, vi, afterEach } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Outlet, Route, Routes, useLocation } from 'react-router-dom';
import { useMorphCommitSignal, useMorphNavigate } from './useMorphNavigate';

function Where() {
  const { pathname } = useLocation();
  return <output data-testid="where">{pathname}</output>;
}

/** Stands in for MyPlantsPage: always mounted, fires the commit signal. */
function Shell({ signal = true }: { signal?: boolean }) {
  return (
    <>
      {signal ? <Signal /> : null}
      <Outlet />
    </>
  );
}

function Signal() {
  useMorphCommitSignal();
  return null;
}

function Go({ to }: { to: string }) {
  const morphTo = useMorphNavigate();
  return (
    <button type="button" onClick={() => morphTo(to)}>
      go
    </button>
  );
}

const renderApp = (signal = true) =>
  render(
    <MemoryRouter initialEntries={['/a']}>
      <Routes>
        <Route element={<Shell signal={signal} />}>
          <Route path="/a" element={<Go to="/b" />} />
          <Route path="/b" element={<p>B page</p>} />
        </Route>
      </Routes>
      <Where />
    </MemoryRouter>
  );

type Update = () => Promise<void>;

function stubViewTransitions() {
  const calls: Update[] = [];
  Object.defineProperty(document, 'startViewTransition', {
    configurable: true,
    writable: true,
    value: vi.fn((update: Update) => {
      calls.push(update);
      return {};
    }),
  });
  return calls;
}

afterEach(() => {
  // Leave jsdom as it was: no View Transitions API.
  delete (document as { startViewTransition?: unknown }).startViewTransition;
});

describe('useMorphNavigate', () => {
  it('without the View Transitions API it navigates plainly', async () => {
    renderApp();
    await userEvent.click(screen.getByRole('button', { name: 'go' }));
    expect(await screen.findByText('B page')).toBeInTheDocument();
    expect(screen.getByTestId('where')).toHaveTextContent('/b');
  });

  it('navigates inside the transition and settles once the new route is in the DOM', async () => {
    const calls = stubViewTransitions();
    renderApp();
    await userEvent.click(screen.getByRole('button', { name: 'go' }));

    // The old snapshot is taken first: nothing has navigated yet.
    expect(calls).toHaveLength(1);
    expect(screen.getByTestId('where')).toHaveTextContent('/a');

    let pageAtSettle: boolean | null = null;
    const started = Date.now();
    const settled = calls[0]().then(() => {
      pageAtSettle = screen.queryByText('B page') !== null;
    });
    await settled;
    expect(pageAtSettle).toBe(true);
    // Settled by the commit signal, not by the 300 ms fallback.
    expect(Date.now() - started).toBeLessThan(250);
    expect(screen.getByTestId('where')).toHaveTextContent('/b');
  });

  it('a navigation that never signals still settles after the fallback', async () => {
    const calls = stubViewTransitions();
    renderApp(false);
    await userEvent.click(screen.getByRole('button', { name: 'go' }));
    const started = Date.now();
    await calls[0]();
    expect(Date.now() - started).toBeGreaterThanOrEqual(250);
    await waitFor(() => expect(screen.getByTestId('where')).toHaveTextContent('/b'));
  });
});
