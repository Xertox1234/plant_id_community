import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/routing/app_router.dart';
import '../../shared/widgets/canopy_notice.dart';
import '../../core/theme/green_thumb_extension.dart';
import '../../services/auth_service.dart';
import 'consent_checkbox.dart';
import 'login_screen.dart'
    show
        AppleSignInButton,
        GoogleSignInButton,
        dismissAfterAuth,
        validateEmail,
        validatePassword;
import 'return_address.dart';
import 'verify_email_screen.dart';

/// Email/password account creation.
///
/// Replaces `PlaceholderScreen(title: 'Register')` (todo 384). A new
/// email/password account is unverified, and the backend refuses its token
/// until the mailed link is opened, so on success this screen swaps its form
/// for the [VerifyEmailPanel] instead of leaving (todo 660).
class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscurePassword = true;
  bool _submitting = false;
  bool _awaitingVerification = false;
  bool _acceptedTerms = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || !_acceptedTerms) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final needsVerification = await ref
          .read(authServiceProvider.notifier)
          .registerWithEmailPassword(
            email: _emailController.text.trim(),
            password: _passwordController.text,
            displayName: _nameController.text.trim(),
          );
      if (!mounted) return;
      if (needsVerification) {
        setState(() => _awaitingVerification = true);
      } else {
        dismissAfterAuth(context);
      }
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;

    return Scaffold(
      appBar: AppBar(title: const Text('Create account')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(ext.padScreen),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _awaitingVerification
                  ? VerifyEmailPanel(
                      onCancel: () =>
                          setState(() => _awaitingVerification = false),
                    )
                  : Form(
                      key: _formKey,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Join Houseplant MD',
                            style: Theme.of(context).textTheme.headlineSmall,
                            textAlign: TextAlign.center,
                          ),
                          SizedBox(height: ext.gapY * 2),
                          TextFormField(
                            controller: _nameController,
                            decoration: const InputDecoration(
                              labelText: 'Display name',
                              prefixIcon: Icon(LucideIcons.user),
                            ),
                            textInputAction: TextInputAction.next,
                            autofillHints: const [AutofillHints.name],
                            enabled: !_submitting,
                            validator: (v) => (v == null || v.trim().isEmpty)
                                ? 'Enter a display name'
                                : null,
                          ),
                          SizedBox(height: ext.gapY),
                          TextFormField(
                            controller: _emailController,
                            decoration: const InputDecoration(
                              labelText: 'Email',
                              prefixIcon: Icon(LucideIcons.mail),
                            ),
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            autofillHints: const [AutofillHints.email],
                            autocorrect: false,
                            enabled: !_submitting,
                            validator: validateEmail,
                          ),
                          SizedBox(height: ext.gapY),
                          TextFormField(
                            controller: _passwordController,
                            decoration: InputDecoration(
                              labelText: 'Password',
                              helperText:
                                  'At least $minPasswordLength characters',
                              prefixIcon: const Icon(LucideIcons.lock),
                              suffixIcon: IconButton(
                                icon: Icon(
                                  _obscurePassword
                                      ? LucideIcons.eye
                                      : LucideIcons.eyeOff,
                                ),
                                tooltip: _obscurePassword
                                    ? 'Show password'
                                    : 'Hide password',
                                onPressed: () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                              ),
                            ),
                            obscureText: _obscurePassword,
                            textInputAction: TextInputAction.next,
                            autofillHints: const [AutofillHints.newPassword],
                            enabled: !_submitting,
                            validator: validatePassword,
                          ),
                          SizedBox(height: ext.gapY),
                          TextFormField(
                            controller: _confirmController,
                            decoration: const InputDecoration(
                              labelText: 'Confirm password',
                              prefixIcon: Icon(LucideIcons.lock),
                            ),
                            obscureText: _obscurePassword,
                            textInputAction: TextInputAction.done,
                            enabled: !_submitting,
                            validator: (v) => v != _passwordController.text
                                ? 'Passwords do not match'
                                : null,
                            onFieldSubmitted: (_) => _submit(),
                          ),
                          if (_error != null) ...[
                            SizedBox(height: ext.gapY),
                            _RegisterErrorBanner(message: _error!),
                          ],
                          SizedBox(height: ext.gapY),
                          ConsentCheckbox(
                            value: _acceptedTerms,
                            onChanged: (v) =>
                                setState(() => _acceptedTerms = v),
                          ),
                          SizedBox(height: ext.gapY),
                          FilledButton(
                            onPressed: (_submitting || !_acceptedTerms)
                                ? null
                                : _submit,
                            child: _submitting
                                ? const SizedBox(
                                    height: 20,
                                    width: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('Create account'),
                          ),
                          SizedBox(height: ext.gapY),
                          // Apple first, at least as prominent as Google
                          // (Guideline 4.8, todo 717); iOS only.
                          AppleSignInButton(
                            enabled: !_submitting && _acceptedTerms,
                            acceptedTerms: _acceptedTerms,
                          ),
                          // Offered here too: Google needs no verification mail,
                          // so it signs in at once. See
                          // AuthService.signInWithGoogle.
                          GoogleSignInButton(
                            enabled: !_submitting && _acceptedTerms,
                            acceptedTerms: _acceptedTerms,
                          ),
                          SizedBox(height: ext.gapY),
                          TextButton(
                            onPressed: _submitting
                                ? null
                                : () => context.pushReplacement(
                                    signInLocation(
                                      AppRoutes.login,
                                      from: returnAddressOf(context),
                                    ),
                                  ),
                            child: const Text(
                              'Already have an account? Sign in',
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Inline error for a failed registration. See the note on the sign-in screen's
/// equivalent about the root SnackBar in `main.dart`.
class _RegisterErrorBanner extends StatelessWidget {
  const _RegisterErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) =>
      CanopyNotice(message: message, tone: CanopyNoticeTone.error);
}
