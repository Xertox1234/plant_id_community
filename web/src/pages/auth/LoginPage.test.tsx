import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { MemoryRouter, Routes, Route, useLocation } from 'react-router-dom';
import { AuthErrorCode } from '../../types/auth';
import LoginPage from './LoginPage';

// Mock useAuth so we can drive login() outcomes and assert call behavior.
// vi.hoisted is required: the vi.mock factory is hoisted above the imports, so it
// cannot close over a plain top-level const (temporal-dead-zone error).
const { mockLogin } = vi.hoisted(() => ({ mockLogin: vi.fn() }));

vi.mock('../../contexts/AuthContext', () => ({
  useAuth: () => ({ login: mockLogin }),
}));

function renderLoginPage() {
  return render(
    <MemoryRouter>
      <LoginPage />
    </MemoryRouter>
  );
}

// Query by placeholder, not label: the field label includes a required "*" span,
// which makes an exact getByLabelText('Password') match brittle.
function fillForm(email: string, password: string) {
  fireEvent.change(screen.getByPlaceholderText('you@example.com'), {
    target: { value: email },
  });
  fireEvent.change(screen.getByPlaceholderText('Enter your password'), {
    target: { value: password },
  });
}

// Exact name, not /sign in/i: the page now also renders a "Sign in with Google"
// button, which a substring regex would ambiguously match.
const submit = () => fireEvent.click(screen.getByRole('button', { name: 'Sign in' }));

describe('LoginPage', () => {
  beforeEach(() => {
    mockLogin.mockReset();
  });

  // Web dead-code audit M4 removed a disabled "Forgot your password?" button
  // that did nothing. Todo 447 brings it back as a real link: allauth's reset
  // page on the API origin, which works end to end (driven in slice A).
  it('links "Forgot password?" to the password reset page on the API origin', () => {
    renderLoginPage();
    const link = screen.getByRole('link', { name: 'Forgot password?' });
    const origin = (import.meta.env.VITE_API_URL || 'http://localhost:8000').replace(/\/+$/, '');
    expect(link).toHaveAttribute('href', `${origin}/accounts/password/reset/`);
  });

  // Audit 2026-11-10 (H6): the form ran every field through the HTML
  // sanitizer, so a password lost everything after a "<" and its outer spaces.
  // A password is never rendered as HTML; it must reach the server as typed.
  it('sends the password exactly as typed', async () => {
    mockLogin.mockResolvedValue({ success: true });
    renderLoginPage();
    const typed = ' x<y 12345 <b>6</b> '; // pragma: allowlist secret

    fillForm('test@example.com', typed);
    submit();

    await waitFor(() =>
      expect(mockLogin).toHaveBeenCalledWith({ email: 'test@example.com', password: typed })
    );
  });

  // Regression for PR #379: the login form wrongly ran the 14-char *new-password*
  // strength rule, locking out every account whose password predates that rule
  // (including the bootstrap superuser). Login must accept any non-empty password.
  it('accepts a short existing password — the 14-char rule must not apply on login', async () => {
    mockLogin.mockResolvedValue({ success: true });
    renderLoginPage();

    fillForm('test@example.com', 'shortpw'); // 7 chars — under the 14-char rule

    submit();

    expect(screen.queryByText(/14 characters/i)).not.toBeInTheDocument();
    await waitFor(() =>
      expect(mockLogin).toHaveBeenCalledWith({
        email: 'test@example.com',
        password: 'shortpw', // pragma: allowlist secret
      })
    );
  });

  it('still requires that a password was entered', () => {
    renderLoginPage();

    fillForm('test@example.com', '');

    submit();

    expect(screen.getByText('Password is required')).toBeInTheDocument();
    expect(mockLogin).not.toHaveBeenCalled();
  });

  // Guards the "[object Object]" fix: the page must render error.message, not the
  // whole AuthError object.
  it('shows the readable server error message, not "[object Object]"', async () => {
    mockLogin.mockResolvedValue({
      success: false,
      error: {
        message: 'Invalid email or password.',
        code: AuthErrorCode.INVALID_CREDENTIALS,
      },
    });
    renderLoginPage();

    fillForm('test@example.com', 'somepassword');

    submit();

    expect(await screen.findByText('Invalid email or password.')).toBeInTheDocument();
    expect(screen.queryByText(/\[object Object\]/)).not.toBeInTheDocument();
  });

  // Audit M26 (todo 278): the server-error banner is a persistent live region.
  // The content-swap — same node, new text — is what makes a screen reader
  // announce it; the conditional mount it replaced generally announces nothing.
  it('swaps the server error into a live region that was already mounted', async () => {
    mockLogin.mockResolvedValue({
      success: false,
      error: { message: 'Invalid email or password.', code: AuthErrorCode.INVALID_CREDENTIALS },
    });
    const { container } = renderLoginPage();

    const region = container.querySelector('[aria-live="assertive"]');
    expect(region).toBeInTheDocument();
    expect(region).toHaveTextContent('');

    fillForm('test@example.com', 'somepassword');
    submit();

    await waitFor(() => expect(region).toHaveTextContent('Invalid email or password.'));
    // Still the same element — not a remount.
    expect(container.querySelector('[aria-live="assertive"]')).toBe(region);
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  it('renders a "Sign in with Google" button alongside the password form', () => {
    renderLoginPage();

    expect(screen.getByRole('button', { name: 'Sign in with Google' })).toBeInTheDocument();
    // The password submit button is still distinctly addressable.
    expect(screen.getByRole('button', { name: 'Sign in' })).toBeInTheDocument();
  });
  // Todo 701: an account that has not accepted the current policy version is
  // refused until the same sign-in is sent again with the acceptance.
  describe('policy re-consent', () => {
    const refusal = {
      success: false,
      error: {
        message: 'The Privacy Policy and Terms of Service have changed.',
        code: AuthErrorCode.CONSENT_REQUIRED,
      },
    };

    it('shows no consent box until the server asks for it', () => {
      renderLoginPage();
      expect(screen.queryByRole('checkbox')).not.toBeInTheDocument();
    });

    it('shows the box from the start when sent here with reason=policy_updated', () => {
      render(
        <MemoryRouter initialEntries={['/login?reason=policy_updated']}>
          <LoginPage />
        </MemoryRouter>
      );
      expect(screen.getByRole('checkbox')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Sign in' })).toBeDisabled();
    });

    it('shows the box and the server message, and blocks submit until it is ticked', async () => {
      mockLogin.mockResolvedValue(refusal);
      renderLoginPage();
      fillForm('test@example.com', 'pw');
      submit();

      const box = await screen.findByRole('checkbox');
      expect(screen.getByText(refusal.error.message)).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Sign in' })).toBeDisabled();

      fireEvent.click(box);
      expect(screen.getByRole('button', { name: 'Sign in' })).toBeEnabled();
    });

    it('sends accepted_terms only after the box is ticked', async () => {
      mockLogin.mockResolvedValueOnce(refusal).mockResolvedValueOnce({ success: true });
      renderLoginPage();
      fillForm('test@example.com', 'pw');
      submit();
      // pragma: allowlist nextline secret
      expect(mockLogin).toHaveBeenLastCalledWith({ email: 'test@example.com', password: 'pw' });

      fireEvent.click(await screen.findByRole('checkbox'));
      submit();

      await waitFor(() =>
        expect(mockLogin).toHaveBeenLastCalledWith({
          email: 'test@example.com',
          password: 'pw', // pragma: allowlist secret
          accepted_terms: true,
        })
      );
    });
  });
  // Forum audit F62/F212: the return path kept only the pathname, so a guest
  // sent here from a board's New Thread came back to a composer with no
  // board, and IdentifyPage's string `from` landed on home.
  describe('return path after signing in', () => {
    function Landed() {
      const { pathname, search, hash } = useLocation();
      return <p data-testid="landed">{`${pathname}${search}${hash}`}</p>;
    }

    async function signInFrom(from: unknown) {
      mockLogin.mockResolvedValue({ success: true });
      render(
        <MemoryRouter initialEntries={[{ pathname: '/login', state: { from } }]}>
          <Routes>
            <Route path="/login" element={<LoginPage />} />
            <Route path="*" element={<Landed />} />
          </Routes>
        </MemoryRouter>
      );
      fillForm('test@example.com', 'pw');
      submit();
      return (await screen.findByTestId('landed')).textContent;
    }

    it('returns to the pathname with its query and hash', async () => {
      expect(
        await signInFrom({ pathname: '/forum/new-thread', search: '?category=ferns', hash: '#top' })
      ).toBe('/forum/new-thread?category=ferns#top');
    });

    it('accepts a bare path string', async () => {
      expect(await signInFrom('/identify')).toBe('/identify');
    });

    it.each([
      ['//evil.example/x'],
      ['/\\evil.example'],
      ['https://evil.example/'],
      [{ pathname: '//evil.example' }],
    ])('goes home rather than off-site for %j', async (from) => {
      expect(await signInFrom(from)).toBe('/');
    });
  });
});
