import { useState, FormEvent, ChangeEvent } from 'react';
import { Link, useNavigate, useLocation, useSearchParams } from 'react-router-dom';
import { useAuth } from '../../contexts/AuthContext';
import Button from '../../components/ui/Button';
import Input from '../../components/ui/Input';
import GoogleSignInButton from '../../components/auth/GoogleSignInButton';
import Divider from '../../components/ui/Divider';
import ConsentCheckbox from '../../components/auth/ConsentCheckbox';
import { AuthErrorCode } from '../../types/auth';
import { getEmailError } from '../../utils/validation';
import { sanitizeInput, sanitizeError } from '../../utils/sanitize';
import { logger } from '../../utils/logger';
import { API_ORIGIN } from '@/config/api';

const PASSWORD_RESET_URL = `${API_ORIGIN}/accounts/password/reset/`;

interface FormData {
  email: string;
  password: string;
}

interface FormErrors {
  email?: string;
  password?: string;
}

interface LocationState {
  // A router Location (ProtectedLayout, the forum's sign-in prompts) or a bare
  // path string (IdentifyPage).
  from?: string | { pathname?: string; search?: string; hash?: string };
}

/**
 * Where to go after signing in: the page the user came from, with its query
 * and hash (a board's `?category=`, a thread's `?page=`), or home. Only an
 * in-app path is accepted: `//host` and `/\host` would leave the site.
 */
function returnPathFrom(state: unknown): string {
  const from = (state as LocationState | null)?.from;
  const path =
    typeof from === 'string'
      ? from
      : from
        ? `${from.pathname ?? ''}${from.search ?? ''}${from.hash ?? ''}`
        : '';
  return /^\/(?![/\\])/.test(path) ? path : '/';
}

/**
 * LoginPage Component
 *
 * User login page with email/password authentication.
 * Features:
 * - Form validation with real-time feedback
 * - Loading state during submission
 * - Error handling for failed authentication
 * - Redirects to intended destination or home after login
 * - Link to signup page for new users
 */
export default function LoginPage() {
  const navigate = useNavigate();
  const location = useLocation();
  const { login } = useAuth();

  // Get the page user was trying to access (for redirect after login)
  const from = returnPathFrom(location.state);

  const [formData, setFormData] = useState<FormData>({
    email: '',
    password: '',
  });

  const [errors, setErrors] = useState<FormErrors>({});
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [serverError, setServerError] = useState<string | null>(null);
  // Set when the server answers that this account must accept the current
  // Privacy Policy and Terms before it is signed in. The box then appears and
  // the next submit carries the acceptance.
  // The server's own sign-in pages send such an account here with
  // ?reason=policy_updated, so the box is shown from the start.
  const [searchParams] = useSearchParams();
  const [needsConsent, setNeedsConsent] = useState(searchParams.get('reason') === 'policy_updated');
  const [acceptedTerms, setAcceptedTerms] = useState(false);

  /**
   * Handle input changes and clear field-specific errors
   */
  const handleChange = (e: ChangeEvent<HTMLInputElement>) => {
    const { name, value } = e.target;

    // Sanitize input to prevent XSS. Never the password: it is not rendered as
    // HTML, and stripping or trimming it sends a different password.
    const sanitizedValue = name === 'password' ? value : sanitizeInput(value);

    setFormData((prev) => ({
      ...prev,
      [name]: sanitizedValue,
    }));

    // Clear error for this field when user starts typing
    if (errors[name as keyof FormErrors]) {
      setErrors((prev) => ({
        ...prev,
        [name]: undefined,
      }));
    }

    // Clear server error when user modifies form
    if (serverError) {
      setServerError(null);
    }
  };

  /**
   * Validate form fields
   * @returns {boolean} True if form is valid
   */
  const validateForm = (): boolean => {
    const newErrors: FormErrors = {};

    const emailError = getEmailError(formData.email);
    if (emailError) {
      newErrors.email = emailError;
    }

    // Login authenticates against an EXISTING password — only require that one was
    // entered. The 14-char strength rule (getPasswordError) applies to NEW
    // passwords on signup/reset only; running it here locked out accounts whose
    // password predates that rule.
    if (!formData.password) {
      newErrors.password = 'Password is required'; // pragma: allowlist secret
    }

    setErrors(newErrors);
    return Object.keys(newErrors).length === 0;
  };

  /**
   * Handle form submission
   */
  const handleSubmit = async (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    setServerError(null);

    // Validate form
    if (!validateForm()) {
      return;
    }

    setIsSubmitting(true);

    try {
      const result = await login({
        email: formData.email,
        password: formData.password,
        ...(needsConsent && acceptedTerms ? { accepted_terms: true } : {}),
      });

      if (result.success) {
        // Redirect to the page user was trying to access, or home
        navigate(from, { replace: true });
      } else if (result.error?.code === AuthErrorCode.CONSENT_REQUIRED) {
        setNeedsConsent(true);
        setServerError(String(sanitizeError(result.error.message)));
      } else {
        // Show the readable message from the structured AuthError, not the whole
        // object — String({message,code,...}) renders the literal "[object Object]".
        const rawError = result.error?.message || 'Login failed. Please try again.';
        setServerError(String(sanitizeError(rawError)));
      }
    } catch (error) {
      logger.error('[LoginPage] Login error:', error);
      setServerError('An unexpected error occurred. Please try again.');
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div className="min-h-[calc(100vh-4rem)] flex items-center justify-center px-4 py-12 bg-surface">
      <div className="w-full max-w-md min-w-[280px]">
        {/* Header */}
        <div className="text-center mb-8 space-y-2">
          <h1 className="text-2xl sm:text-3xl font-bold text-ink">Welcome back</h1>
          <p className="text-sm sm:text-base text-ink-3">Sign in to your PlantID account</p>
        </div>

        {/* Login Form */}
        <div className="bg-surface-2 shadow-sm border border-line rounded-lg p-8">
          {/* Server Error — a persistent live region whose text swaps (audit
              M26). A conditionally-mounted `role="alert"` is generally NOT
              announced: the region has to be in the DOM before its content
              changes. Deliberately OUTSIDE the form's `space-y-6` — an
              always-present first child would give the first field a 1.5rem
              top margin it never had, so the empty state carries its own
              `mb-6` instead. */}
          <div
            aria-live="assertive"
            aria-atomic="true"
            className={
              serverError
                ? 'mb-6 p-4 bg-error/10 border border-error rounded-lg text-ink text-sm'
                : 'sr-only'
            }
          >
            {serverError}
          </div>
          <form onSubmit={handleSubmit} className="space-y-6" noValidate>
            {/* Email Field */}
            <Input
              type="email"
              label="Email address"
              name="email"
              value={formData.email}
              onChange={handleChange}
              error={errors.email}
              placeholder="you@example.com"
              required
              autoComplete="email"
              disabled={isSubmitting}
            />

            {/* Password Field */}
            <Input
              type="password"
              label="Password"
              name="password"
              value={formData.password}
              onChange={handleChange}
              error={errors.password}
              placeholder="Enter your password"
              required
              autoComplete="current-password"
              disabled={isSubmitting}
            />

            {/* Password reset is allauth's page on the API origin (todo 447). It
                is also how the owner of an address someone else registered
                takes the account back. */}
            <div className="-mt-2 text-right text-sm">
              <a
                href={PASSWORD_RESET_URL}
                className="font-medium text-primary hover:text-primary/80 transition-colors"
              >
                Forgot password?
              </a>
            </div>

            {needsConsent && (
              <ConsentCheckbox
                checked={acceptedTerms}
                onChange={setAcceptedTerms}
                disabled={isSubmitting}
              />
            )}

            {/* Submit Button */}
            <Button
              type="submit"
              variant="primary"
              size="md"
              loading={isSubmitting}
              disabled={isSubmitting || (needsConsent && !acceptedTerms)}
              className="w-full"
            >
              {isSubmitting ? 'Signing in...' : 'Sign in'}
            </Button>
          </form>

          <Divider label="or" />

          {/* Google OAuth */}
          <GoogleSignInButton label="Sign in with Google" disabled={isSubmitting} />

          {/* Signup Link */}
          <div className="mt-6 text-center text-sm">
            <span className="text-ink-3">Don't have an account? </span>
            <Link
              to="/signup"
              className="font-medium text-primary hover:text-primary/80 transition-colors"
            >
              Sign up
            </Link>
          </div>
        </div>
      </div>
    </div>
  );
}
