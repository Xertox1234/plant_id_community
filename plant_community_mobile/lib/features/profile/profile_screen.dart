import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/routing/app_router.dart';
import '../../core/theme/green_thumb_extension.dart';
import '../forum/widgets/author_identity.dart' show forumAvatarRadius;
import '../../models/user_profile.dart';
import '../../services/user_profile_service.dart';
import '../../services/auth_service.dart';
import '../../shared/widgets/canopy_surfaces.dart';
import 'forum_notification_settings_card.dart';
import 'package:plant_community_mobile/core/routing/main_shell.dart';

/// User profile screen displaying user information and settings
///
/// Features:
/// - Profile header with avatar, name, email
/// - Stats (plants identified, collections, forum posts)
/// - Profile details (bio, location, website, experience)
/// - Settings (notifications, privacy)
/// - Logout button
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Auth is checked BEFORE userProfileServiceProvider is watched, and that
    // order is load-bearing. That provider auto-fetches GET /auth/user/ in
    // build(); signed out it 401s, Riverpod 3.x reschedules the failed fetch on
    // a backoff timer forever, and the screen rendered "Failed to load profile"
    // over the raw exception string with a Retry that could never succeed --
    // on the one tab that is supposed to offer sign-in. Watching it first would
    // reinstate exactly that (todo 384).
    final isAuthenticated = ref.watch(
      authServiceProvider.select((s) => s.isAuthenticated),
    );
    if (!isAuthenticated) {
      return const _SignedOutProfile();
    }

    final profileAsync = ref.watch(userProfileServiceProvider);
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.settings),
            tooltip: 'Settings',
            onPressed: () => context.push(AppRoutes.settings),
          ),
          IconButton(
            icon: const Icon(LucideIcons.pencil),
            tooltip: 'Edit profile',
            onPressed: () => context.push(AppRoutes.editProfile),
          ),
        ],
      ),
      body: profileAsync.when(
        data: (profile) {
          if (profile == null) {
            return const Center(child: Text('No profile data available'));
          }

          return RefreshIndicator(
            onRefresh: () async {
              await ref.read(userProfileServiceProvider.notifier).refresh();
            },
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding:
                  EdgeInsets.all(ext.padScreen) +
                  MainShell.fabClearanceOf(context),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Profile Header
                  _ProfileHeader(profile: profile),

                  SizedBox(height: ext.gapY * 2),

                  // Stats Cards
                  _StatsSection(profile: profile),

                  SizedBox(height: ext.gapY * 2),

                  // Profile Details Section
                  _ProfileDetailsSection(profile: profile),

                  SizedBox(height: ext.gapY * 2),

                  // Settings Section
                  _SettingsSection(profile: profile),

                  SizedBox(height: ext.gapY * 2),

                  // Logout Button
                  _LogoutButton(),

                  SizedBox(height: ext.gapY * 2),
                ],
              ),
            ),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) => Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                LucideIcons.circleAlert,
                size: 64,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                'Failed to load profile',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                error.toString(),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () {
                  ref.read(userProfileServiceProvider.notifier).refresh();
                },
                icon: const Icon(LucideIcons.refreshCw),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Profile header with avatar, name, and email
class _ProfileHeader extends StatelessWidget {
  final UserProfile profile;

  const _ProfileHeader({required this.profile});

  @override
  Widget build(BuildContext context) {
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;
    return CanopyCard(
      padding: EdgeInsets.all(ext.padCard),
      child: Column(
        children: [
          // Avatar: a rounded square, the same shape as the forum avatar.
          SizedBox.square(
            dimension: 100,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: forumAvatarRadius(100),
                image: profile.avatar != null
                    ? DecorationImage(
                        image: NetworkImage(profile.avatar!),
                        fit: BoxFit.cover,
                        onError: (error, _) {
                          if (kDebugMode) {
                            debugPrint(
                              '[PROFILE] Avatar image failed to load: $error',
                            );
                          }
                        },
                      )
                    : null,
              ),
              child: profile.avatar == null
                  ? Center(
                      // Sized to the square, not the text scale, as
                      // CircleAvatar did.
                      child: MediaQuery.withNoTextScaling(
                        child: Text(
                          profile.username.isNotEmpty
                              ? profile.username[0].toUpperCase()
                              : '?',
                          style: Theme.of(context).textTheme.headlineLarge
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onPrimaryContainer,
                              ),
                        ),
                      ),
                    )
                  : null,
            ),
          ),

          const SizedBox(height: 16),

          // Display name
          Text(
            profile.fullName,
            style: Theme.of(context).textTheme.headlineMedium,
            textAlign: TextAlign.center,
          ),

          const SizedBox(height: 4),

          // Username
          Text(
            '@${profile.username}',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 0.06 * 11,
              color: ext.ink3,
            ),
          ),

          const SizedBox(height: 4),

          // Email
          Text(
            profile.email,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: ext.ink2),
          ),
        ],
      ),
    );
  }
}

/// Stats section showing user metrics
class _StatsSection extends StatelessWidget {
  final UserProfile profile;

  const _StatsSection({required this.profile});

  @override
  Widget build(BuildContext context) {
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;
    return Row(
      children: [
        Expanded(
          child: _StatCard(
            label: 'Plants Identified',
            value: profile.plantsIdentified.toString(),
            icon: LucideIcons.leaf,
          ),
        ),
        SizedBox(width: ext.gapY),
        Expanded(
          child: _StatCard(
            label: 'Collections',
            value: profile.plantCollectionsCount.toString(),
            icon: LucideIcons.library,
          ),
        ),
        SizedBox(width: ext.gapY),
        Expanded(
          child: _StatCard(
            label: 'Forum Posts',
            value: profile.forumPostsCount.toString(),
            icon: LucideIcons.messagesSquare,
          ),
        ),
      ],
    );
  }
}

/// Individual stat card
class _StatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;

  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;
    return CanopyCard(
      padding: EdgeInsets.all(ext.padCard * 0.75),
      child: Column(
        children: [
          Icon(icon, size: 32, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          Text(
            value,
            style: Theme.of(
              context,
            ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: ext.ink3),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// Profile details section showing bio, location, etc.
class _ProfileDetailsSection extends StatelessWidget {
  final UserProfile profile;

  const _ProfileDetailsSection({required this.profile});

  @override
  Widget build(BuildContext context) {
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;
    return CanopyCard(
      padding: EdgeInsets.all(ext.padCard),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Profile Details',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 0.06 * 11,
              color: ext.ink3,
            ),
          ),
          const Divider(),

          // Bio
          if (profile.bio != null && profile.bio!.isNotEmpty) ...[
            _DetailRow(
              icon: LucideIcons.info,
              label: 'Bio',
              value: profile.bio!,
            ),
            const SizedBox(height: 12),
          ],

          // Location
          if (profile.location != null && profile.location!.isNotEmpty) ...[
            _DetailRow(
              icon: LucideIcons.mapPin,
              label: 'Location',
              value: profile.location!,
            ),
            const SizedBox(height: 12),
          ],

          // Website
          if (profile.website != null && profile.website!.isNotEmpty) ...[
            _DetailRow(
              icon: LucideIcons.link,
              label: 'Website',
              value: profile.website!,
            ),
            const SizedBox(height: 12),
          ],

          // Gardening Experience
          if (profile.gardeningExperience != null &&
              profile.gardeningExperience!.isNotEmpty) ...[
            _DetailRow(
              icon: LucideIcons.trophy,
              label: 'Experience',
              value: profile.gardeningExperience!,
            ),
            const SizedBox(height: 12),
          ],

          // Member since
          _DetailRow(
            icon: LucideIcons.calendar,
            label: 'Member Since',
            value: _formatDate(profile.dateJoined),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime date) {
    final months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${date.year}';
  }
}

/// Detail row displaying an icon, label, and value
class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.secondary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Text(value, style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
        ),
      ],
    );
  }
}

/// Settings section for notifications and privacy
class _SettingsSection extends ConsumerWidget {
  final UserProfile profile;

  const _SettingsSection({required this.profile});

  /// Apply a single notification-preference toggle. The switch shows the
  /// provider's state, which only a successful save changes, so a failed
  /// save leaves it where it was. On failure, surface a snackbar (a 429 from
  /// the shared `profile_updates` throttle gets its own words, todo 651) and
  /// refresh so the switch shows the real backend state.
  Future<void> _applyPreference(
    BuildContext context,
    WidgetRef ref,
    Future<void> Function() update,
  ) async {
    try {
      await update();
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            notificationErrorText(e, action: 'Failed to update preferences'),
          ),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      ref.read(userProfileServiceProvider.notifier).refresh();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(userProfileServiceProvider.notifier);
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;
    return CanopyCard(
      padding: EdgeInsets.all(ext.padCard),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Settings',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 0.06 * 11,
              color: ext.ink3,
            ),
          ),
          const Divider(),

          // Account-wide master switches, shared with web Settings (todo
          // 620, docs/notifications-policy.md). They sit above the forum
          // card below and never rewrite it.
          SwitchListTile(
            title: const Text('Email notifications'),
            subtitle: const Text(
              'Off stops every optional email, the forum digest included. '
              'Security email always sends. The blog newsletter has its own '
              'unsubscribe link.',
            ),
            value: profile.emailNotifications,
            onChanged: (value) => _applyPreference(
              context,
              ref,
              () => notifier.updateProfile(emailNotifications: value),
            ),
            secondary: const Icon(LucideIcons.mail),
          ),

          // Inert: nothing in production sends an identification update
          // yet, so the label promises nothing (owner decision 2026-10-12,
          // todo 620: relabel, no "Plant ID" branding).
          SwitchListTile(
            title: const Text('Plant identification updates'),
            subtitle: const Text('Coming soon. Nothing is sent yet.'),
            value: profile.plantIdNotifications,
            onChanged: (value) => _applyPreference(
              context,
              ref,
              () => notifier.updateProfile(plantIdNotifications: value),
            ),
            secondary: const Icon(LucideIcons.leaf),
          ),

          SwitchListTile(
            title: const Text('Forum notifications'),
            subtitle: const Text(
              'Off stops all forum push and forum email. Your forum inbox '
              'still shows everything.',
            ),
            value: profile.forumNotifications,
            onChanged: (value) => _applyPreference(
              context,
              ref,
              () => notifier.updateProfile(forumNotifications: value),
            ),
            secondary: const Icon(LucideIcons.messagesSquare),
          ),

          SwitchListTile(
            title: const Text('Usage records'),
            subtitle: const Text(
              'On, we record which links in our emails you open and which '
              'blog posts you read while signed in. Off stops both.',
            ),
            value: profile.usageRecords,
            onChanged: (value) => _applyPreference(
              context,
              ref,
              () => notifier.updateProfile(usageRecords: value),
            ),
            secondary: const Icon(LucideIcons.chartNoAxesColumn),
          ),

          const Divider(),

          _EventNoticeSwitches(
            profile: profile,
            save: (update) => _applyPreference(context, ref, update),
          ),

          const Divider(),

          // Digest + per-event matrix, the same fields web Settings edits.
          ForumNotificationSettingsCard(
            emailOn: profile.emailNotifications,
            forumOn: profile.forumNotifications,
          ),

          const Divider(),

          // The viewer's own forum photo library (todo 374)
          ListTile(
            leading: const Icon(LucideIcons.images),
            title: const Text('My forum photos'),
            subtitle: const Text('Photos you shared in forum posts'),
            trailing: const Icon(LucideIcons.chevronRight),
            onTap: () => context.push(AppRoutes.forumMyImages),
          ),
        ],
      ),
    );
  }
}

/// Push and email about the events the member is attending
/// (docs/notifications-policy.md). One is saved at a time.
class _EventNoticeSwitches extends ConsumerStatefulWidget {
  const _EventNoticeSwitches({required this.profile, required this.save});

  final UserProfile profile;

  /// Runs an update, and says so if it fails.
  final Future<void> Function(Future<void> Function() update) save;

  @override
  ConsumerState<_EventNoticeSwitches> createState() =>
      _EventNoticeSwitchesState();
}

class _EventNoticeSwitchesState extends ConsumerState<_EventNoticeSwitches> {
  bool _isSaving = false;

  Future<void> _save({bool? push, bool? email}) async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    final notifier = ref.read(userProfileServiceProvider.notifier);
    await widget.save(
      () => notifier.updateProfile(
        eventPushNotifications: push,
        eventEmailNotifications: email,
      ),
    );
    if (mounted) setState(() => _isSaving = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profile = widget.profile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            'Events you’re attending',
            style: theme.textTheme.titleSmall,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Text(
            'When a date is cancelled, moved or back on.',
            style: theme.textTheme.bodySmall,
          ),
        ),
        SwitchListTile(
          title: const Text('Push', semanticsLabel: 'Event push notifications'),
          value: profile.eventPushNotifications,
          onChanged: _isSaving ? null : (on) => _save(push: on),
        ),
        // One for screen readers: the line is read with the switch.
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                title: const Text(
                  'Email',
                  semanticsLabel: 'Event email notifications',
                ),
                value: profile.eventEmailNotifications,
                onChanged: _isSaving ? null : (on) => _save(email: on),
              ),
              if (!profile.emailNotifications)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Semantics(
                    // Its own node, or it is read before the switch.
                    container: true,
                    liveRegion: true,
                    child: Text(
                      'Event email is held back while Email notifications is '
                      'off.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Logout button
class _LogoutButton extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return OutlinedButton.icon(
      onPressed: () async {
        // Show confirmation dialog
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Logout'),
            content: const Text('Are you sure you want to logout?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Logout'),
              ),
            ],
          ),
        );

        if (confirmed == true) {
          // Check context is still mounted before async operation
          if (!context.mounted) return;

          try {
            // Logout
            await ref.read(authServiceProvider.notifier).signOut();

            // Clear profile
            ref.read(userProfileServiceProvider.notifier).clear();

            // Check context is still mounted after async operation
            if (!context.mounted) return;

            // Show success message
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Logged out successfully')),
            );

            // Leave the (auth-protected) profile screen for the login route.
            context.go(AppRoutes.login);
          } catch (e) {
            if (!context.mounted) return;

            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                // Fixed text, never the raw exception (todo 704, audit L8).
                content: Text(
                  e is AuthException ? e.message : signOutFailedMessage,
                ),
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
            );
          }
        }
      },
      icon: const Icon(LucideIcons.logOut),
      label: const Text('Logout'),
      style: OutlinedButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.error,
        side: BorderSide(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

/// What the Profile tab shows when nobody is signed in.
///
/// This is the app's ONLY entry point to authentication. Before todo 384 there
/// was none at all: `/login` was linked from exactly one place — the logout
/// button on this screen — and nothing anywhere navigated to `/profile`, so
/// there was no path from launch to sign-in. The owner's report on TestFlight
/// build 5 was literally *"I do not see any way to log in"*.
///
/// Deliberately NOT a router redirect to `/login`. This is a shell branch root;
/// redirecting out of one desyncs `StatefulShellRoute`'s branch index, and a
/// tab that bounces you elsewhere the moment you tap it reads as broken. Same
/// shape `MyPlantsScreen` already uses for its null-uid case.
class _SignedOutProfile extends StatelessWidget {
  const _SignedOutProfile();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.settings),
            tooltip: 'Settings',
            onPressed: () => context.push(AppRoutes.settings),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding:
                EdgeInsets.all(ext.padScreen) +
                MainShell.fabClearanceOf(context),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.user,
                    size: 64,
                    color: cs.primary,
                    semanticLabel: null,
                  ),
                  SizedBox(height: ext.gapY),
                  Text(
                    'Sign in to Houseplant MD',
                    style: Theme.of(context).textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  SizedBox(height: ext.gapY),
                  Text(
                    'Save the plants you identify, track their care, and join '
                    'the community forum.',
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(color: ext.ink2),
                    textAlign: TextAlign.center,
                  ),
                  SizedBox(height: ext.gapY * 2),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => context.push(AppRoutes.login),
                      child: const Text('Sign in'),
                    ),
                  ),
                  SizedBox(height: ext.gapY),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () => context.push(AppRoutes.register),
                      child: const Text('Create an account'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
