import { readFileSync } from 'node:fs';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { act, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { BrowserRouter, Link, Route, Routes, useNavigate } from 'react-router-dom';
import { useLeaveGuard } from './useLeaveGuard';

function Form({ active }: { active: boolean }) {
  const guard = useLeaveGuard(active);
  const navigate = useNavigate();
  return (
    <>
      <p>Form</p>
      <a href="#main">Skip</a>
      <button
        onClick={() => {
          guard.release();
          void navigate('/done');
        }}
      >
        Save
      </button>
      {guard.asking && (
        <div role="dialog">
          <button onClick={guard.stay}>Stay</button>
          <button onClick={guard.leave}>Leave</button>
        </div>
      )}
    </>
  );
}

function App({ active }: { active: boolean }) {
  const navigate = useNavigate();
  return (
    <>
      <Link to="/other">Sidebar link</Link>
      <button onClick={() => void navigate('/search')}>Palette</button>
      <Routes>
        <Route path="/form" element={<Form active={active} />} />
        <Route path="*" element={<p>Elsewhere</p>} />
      </Routes>
    </>
  );
}
const app = (active = true) => (
  <BrowserRouter>
    <App active={active} />
  </BrowserRouter>
);
const press = (name: string) => userEvent.click(screen.getByText(name));
const path = () => window.location.pathname;
/** The browser's own Back, which answers later. */
const back = () => act(async () => window.history.back());

beforeEach(async () => {
  window.history.pushState(null, '', '/list');
  render(app(false)).unmount();
  window.history.pushState({ idx: 1 }, '', '/form');
});
afterEach(() => window.history.replaceState(null, '', '/'));

describe('useLeaveGuard', () => {
  it('asks before any link or navigation in the app, then goes there', async () => {
    render(app());
    await press('Sidebar link');
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    expect(path()).toBe('/form');
    await press('Stay');
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(screen.getByText('Form')).toBeInTheDocument();

    await press('Palette');
    await press('Leave');
    expect(path()).toBe('/search');
    expect(screen.getByText('Elsewhere')).toBeInTheDocument();
  });

  it("asks on the browser's Back and keeps the address, then goes back", async () => {
    render(app());
    await back();
    expect(await screen.findByRole('dialog')).toBeInTheDocument();
    await waitFor(() => expect(path()).toBe('/form'));
    expect(screen.getByText('Form')).toBeInTheDocument();
    await press('Stay');

    // Back again asks again.
    await back();
    expect(await screen.findByRole('dialog')).toBeInTheDocument();
    await waitFor(() => expect(path()).toBe('/form'));
    await press('Leave');
    await waitFor(() => expect(path()).toBe('/list'));
    expect(await screen.findByText('Elsewhere')).toBeInTheDocument();
  });

  it('listens before the router does: Chrome goes by order, not by capture', () => {
    const main = readFileSync('src/main.tsx', 'utf8');
    const guard = main.indexOf("import './utils/popGuard'");
    expect(guard).toBeGreaterThan(-1);
    expect(guard).toBeLessThan(main.indexOf("from 'react-router-dom'"));
  });

  it('lets a jump within the page through', async () => {
    render(app());
    await act(async () => {
      window.location.hash = 'main';
    });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(path()).toBe('/form');
  });

  it('asks before the tab closes', () => {
    const leaving = () => {
      const event = new Event('beforeunload', { cancelable: true });
      window.dispatchEvent(event);
      return event.defaultPrevented;
    };
    const { rerender, unmount } = render(app());
    expect(leaving()).toBe(true);
    rerender(app(false));
    expect(leaving()).toBe(false);
    rerender(app());
    unmount();
    expect(leaving()).toBe(false);
  });

  it('does not ask with nothing to lose, or once released', async () => {
    const { rerender } = render(app());
    await press('Save');
    expect(path()).toBe('/done');
    act(() => window.history.replaceState({ idx: 1 }, '', '/form'));
    rerender(app(false));
    await press('Sidebar link');
    expect(path()).toBe('/other');
    // The guard is gone with its page.
    await press('Palette');
    expect(path()).toBe('/search');
  });
});
