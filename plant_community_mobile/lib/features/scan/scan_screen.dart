import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/constants/app_spacing.dart';
import '../../core/routing/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_typography.dart';
import '../../services/api_service.dart';
import '../my_plants/data/my_plants_view.dart';
import 'capture_session.dart';
import 'capture_steps.dart';
import 'frame_quality.dart';
import 'hint_stabilizer.dart';
import 'scan_camera.dart';
import 'scan_job_api.dart';
import 'scan_job_tracker.dart';
import 'shot_files.dart';
import 'widgets/camera_permission_view.dart';
import 'widgets/capture_controls.dart';
import 'widgets/hint_chip.dart';
import 'widgets/scan_job_pill.dart';
import 'widgets/shot_tray.dart';
import 'widgets/submit_overlay.dart';
import 'widgets/step_chips.dart';
import 'widgets/viewfinder_frame.dart';

/// The full-screen guided scan: live preview, viewfinder, hints, the shot
/// tray, step chips and capture controls.
///
/// Session state lives in [captureSessionProvider], so the camera can be torn
/// down and rebuilt on app lifecycle changes without losing shots.
///
/// Done hands the capture to [scanJobTrackerProvider] and closes: the scan
/// runs as a background job, followed by the app-wide [ScanJobPill]. Opened
/// while a job is still running (or failed), the screen shows that job's
/// status instead of starting the camera.
class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({
    super.key,
    this.onDone,
    this.initialMode = ScanMode.diagnose,
    this.plantUuid,
  });

  /// The My Plants plant being re-scanned; the new scan is linked to it.
  final String? plantUuid;

  /// The mode the camera opens in. Diagnose is the default; the Home
  /// "Just identify a plant" link opens identify.
  final ScanMode initialMode;

  /// Receives the finished capture. Null submits it as a background job.
  final ValueChanged<CaptureResult>? onDone;

  /// Shown when a re-scan's plant is no longer in My Plants (server 404).
  static const plantGoneMessage = "This plant isn't in My Plants any more.";

  static const rescanHeaderKey = Key('scan-rescan-header');
  static const shutterKey = Key('scan-shutter');
  static const skipKey = Key('scan-skip');
  static const doneKey = Key('scan-done');
  static const galleryKey = Key('scan-gallery');
  static const torchKey = Key('scan-torch');
  static const closeKey = Key('scan-close');
  static const modeChipKey = Key('scan-mode-chip');
  static const statusViewKey = Key('scan-status-view');

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen>
    with WidgetsBindingObserver {
  ScanCamera? _camera;

  /// Bumped by every start and teardown; a start that sees it move aborts.
  int _epoch = 0;
  bool _starting = false;

  /// The release of the previous camera; the next start waits for it so two
  /// cameras are never open at once.
  Future<void>? _teardown;
  bool _ready = false;
  ScanCameraError? _error;
  bool _capturing = false;
  bool _torchOn = false;
  bool _submitting = false;

  /// A job is running (or failed): show its status, never the camera.
  bool _statusView = false;

  /// Set once the screen is closing for good, so nothing restarts the camera.
  bool _leaving = false;
  double _zoom = 1;
  double _zoomAtStart = 1;

  ThemeData? _darkChrome;

  FrameSample? _previous;
  late HintStabilizer _stabilizer;
  FrameHint? _hint;

  @override
  void initState() {
    super.initState();
    // Portrait lock for phones. iPadOS ignores it in multitasking, so the
    // preview crop follows the viewport's orientation (previewAspectFor).
    unawaited(
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]),
    );
    WidgetsBinding.instance.addObserver(this);
    _resetAnalysis();
    ref.listenManual(
      _sessionProvider.select((s) => (s.mode, s.stepIndex)),
      (_, _) => setState(_resetAnalysis),
    );
    // Loaded while the user shoots, so a refusal can name the limits.
    ref.listenManual(scanAllowanceProvider, (_, _) {});
    ref.listenManual(
      scanJobTrackerProvider.select((s) => s.phase),
      _onTrackerPhase,
    );
    final phase = ref.read(scanJobTrackerProvider).phase;
    _statusView = phase != TrackerPhase.idle && phase != TrackerPhase.ready;
    if (!_statusView) unawaited(_startCamera());
  }

  /// The status view's job ended without a result to view (cancelled or
  /// dismissed): nothing is running any more, so the camera can start.
  void _onTrackerPhase(TrackerPhase? previous, TrackerPhase next) {
    if (!_statusView || _leaving || next != TrackerPhase.idle) return;
    if (previous == null || previous == TrackerPhase.idle) return;
    setState(() => _statusView = false);
    unawaited(_startCamera());
  }

  @override
  void dispose() {
    unawaited(SystemChrome.setPreferredOrientations(const []));
    WidgetsBinding.instance.removeObserver(this);
    _teardownCamera(rebuild: false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive ||
          AppLifecycleState.hidden ||
          AppLifecycleState.paused:
        _teardownCamera();
      case AppLifecycleState.resumed:
        // Mid-submit the camera stays off; the error path restarts it.
        if (_camera == null &&
            !_starting &&
            !_submitting &&
            !_statusView &&
            !_leaving) {
          setState(() {});
          unawaited(_startCamera());
        }
      case AppLifecycleState.detached:
        break;
    }
  }

  void _resetAnalysis() {
    _previous = null;
    _stabilizer = HintStabilizer(clock: ref.read(hintClockProvider));
    _hint = null;
  }

  // ── camera lifecycle ─────────────────────────────────────────────────────

  Future<void> _startCamera() async {
    final epoch = ++_epoch;
    // Plain assignment: this runs from initState, where setState is illegal;
    // the resume path schedules its own rebuild.
    _starting = true;
    _ready = false;
    _error = null;
    final previous = _teardown;
    if (previous != null) await previous;
    if (!mounted || epoch != _epoch) return;
    final camera = ref.read(scanCameraFactoryProvider)();
    _camera = camera;
    _starting = false;
    try {
      await camera.initialize();
    } catch (e) {
      // A camera torn down mid-initialize is stale; its error is noise.
      if (!mounted || !identical(_camera, camera)) return;
      _camera = null;
      unawaited(_quietly(camera.dispose));
      setState(
        () => _error = e is ScanCameraException
            ? e.error
            : ScanCameraError.unavailable,
      );
      return;
    }
    if (!mounted || !identical(_camera, camera)) return;
    setState(() {
      _ready = true;
      _zoom = camera.minZoom;
    });
    await _quietly(() => camera.startFrames((s) => _onSample(camera, s)));
  }

  /// Stops and disposes the live camera once; a no-op when there is none.
  void _teardownCamera({bool rebuild = true}) {
    _epoch++; // Cancels a start still waiting on a previous release.
    _starting = false;
    final camera = _camera;
    if (camera == null) return;
    _camera = null;
    _ready = false;
    final torchWasOn = _torchOn;
    _torchOn = false;
    _capturing = false;
    final release = () async {
      if (torchWasOn) await _quietly(() => camera.setTorch(false));
      await _quietly(camera.stopFrames);
      await _quietly(camera.dispose);
    }();
    _teardown = release;
    unawaited(
      release.whenComplete(() {
        if (identical(_teardown, release)) _teardown = null;
      }),
    );
    if (rebuild && mounted) setState(_resetAnalysis);
  }

  /// Camera calls are best effort from gestures: never throw to the framework.
  static Future<void> _quietly(Future<void> Function() call) async {
    try {
      await call();
    } catch (_) {}
  }

  // ── frame analysis ───────────────────────────────────────────────────────

  void _onSample(ScanCamera from, FrameSample sample) {
    if (!mounted || !identical(from, _camera)) return;
    final role = ref.read(_sessionProvider).currentRole;
    final raw = assessFrame(sample, _previous, role);
    _previous = sample;
    final shown = _stabilizer.push(raw);
    if (_stabilizer.justLocked) unawaited(HapticFeedback.selectionClick());
    if (shown != _hint) setState(() => _hint = shown);
  }

  // ── actions ──────────────────────────────────────────────────────────────

  CaptureSessionProvider get _sessionProvider =>
      captureSessionProvider(widget.initialMode);

  CaptureSession get _session => ref.read(_sessionProvider.notifier);

  Future<void> _shoot() async {
    final camera = _camera;
    if (camera == null || !_ready || _capturing) return;
    setState(() => _capturing = true);
    unawaited(HapticFeedback.lightImpact());
    // Read before the await: ref is unusable once the screen is disposed.
    final deleteFiles = ref.read(shotFileDeleterProvider);
    String? path;
    try {
      path = await camera.takePicture();
    } catch (_) {
      path = null;
    }
    if (!mounted) {
      // The session is gone with the screen: nobody else will delete it.
      if (path != null) deleteFiles([path]);
      return;
    }
    setState(() => _capturing = false);
    // A shot that landed just before a teardown is still a good shot.
    if (path != null) {
      _session.addShot(path);
    } else {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text("Couldn't take that photo. Try again.")),
      );
    }
  }

  Future<void> _pickFromGallery({bool finishWhenReady = false}) async {
    XFile? file;
    try {
      file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1080,
        maxHeight: 1080,
        imageQuality: 85,
      );
    } catch (_) {
      file = null;
    }
    if (!mounted || file == null) return;
    _session.addShot(file.path);
    // With no camera there is nothing more to guide: one photo and go.
    if (finishWhenReady && ref.read(_sessionProvider).canFinish) {
      _finish();
    }
  }

  void _finish() {
    final result = _session.finish();
    final onDone = widget.onDone;
    if (onDone != null) {
      onDone(result);
      return;
    }
    unawaited(_submit(result));
  }

  Future<void> _submit(CaptureResult result) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    // Nothing to aim at under the overlay: torch off, frames and camera off.
    final hadCamera = _camera != null || _starting;
    _teardownCamera();
    try {
      await ref
          .read(scanJobTrackerProvider.notifier)
          .submit(result, plantUuid: widget.plantUuid);
      if (!mounted) return;
      // The job runs on; the app-wide pill follows it from here.
      _leaving = true;
      context.pop();
    } on ScanRefused catch (e) {
      if (!mounted) return;
      if (e.code == 'scan_in_progress') {
        _showStatusView();
        return;
      }
      _submitFailed(
        hadCamera,
        scanRefusalMessage(
          e,
          mode: result.mode,
          allowance: ref.read(scanAllowanceProvider).value,
        ),
      );
    } on ScanAlreadyRunning {
      // The tracker already has a scan running: show that one.
      if (mounted) _showStatusView();
    } catch (e) {
      if (!mounted) return;
      _submitFailed(
        hadCamera,
        // The server answers 404 to a re-scan of a plant that is gone.
        widget.plantUuid != null && e is ApiException && e.statusCode == 404
            ? ScanScreen.plantGoneMessage
            : e is ApiException
            ? e.message
            : "Couldn't start the check. Try again.",
      );
    }
  }

  void _showStatusView() => setState(() {
    _submitting = false;
    _statusView = true;
  });

  /// The session is untouched, so the shots are still in the tray.
  void _submitFailed(bool hadCamera, String? message) {
    setState(() => _submitting = false);
    if (hadCamera) unawaited(_startCamera());
    if (message == null) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }

  /// The status view's "View": the result replaces the camera.
  /// The result screen tells the tracker once it has loaded
  /// (`ScanJobTracker.viewed`), which saves an unsaved result and keeps a
  /// degraded job's capture for Try again.
  void _viewFromStatus(ScanJob job) {
    _leaving = true;
    context.pushReplacement(scanResultPath(job.id));
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null) return;
    final next = !_torchOn;
    setState(() => _torchOn = next);
    await _quietly(() => camera.setTorch(next));
  }

  void _focusAt(TapUpDetails d, Size size) {
    final camera = _camera;
    if (camera == null || !_ready || size.isEmpty) return;
    final p = focusPointFor(
      d.localPosition,
      size,
      previewAspectFor(size, camera.previewAspectRatio),
    );
    unawaited(_quietly(() => camera.setFocusPoint(p)));
  }

  void _zoomBy(ScaleUpdateDetails d) {
    final camera = _camera;
    if (camera == null || !_ready || d.pointerCount < 2) return;
    if (!(camera.maxZoom > camera.minZoom)) return;
    final level = (_zoomAtStart * d.scale)
        .clamp(camera.minZoom, camera.maxZoom)
        .toDouble();
    if (level == _zoom) return;
    _zoom = level;
    unawaited(_quietly(() => camera.setZoom(level)));
  }

  // ── layout ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(_sessionProvider);
    final upload = ref.watch(
      scanJobTrackerProvider.select((s) => s.uploadProgress),
    );
    final theme = Theme.of(context);
    // The chrome sits on a camera image, which is always dark: resolve the
    // Canopy tokens in dark mode so ink stays legible in light mode too.
    final chromeTheme = theme.brightness == Brightness.dark
        ? theme
        : _darkChrome ??= AppTheme.build(
            Brightness.dark,
            AppTheme.defaultDensity,
          );
    return Theme(
      data: chromeTheme,
      // No back-out mid-submit: the request cannot be cancelled.
      child: PopScope(
        canPop: !_submitting,
        child: Scaffold(
          backgroundColor: chromeTheme.colorScheme.scrim,
          body: _statusView
              ? SafeArea(child: _buildStatus())
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_error == null) _buildPreview(),
                    SafeArea(
                      child: _error == null
                          ? _buildGuide(session)
                          : _buildError(_error!),
                    ),
                    if (_submitting) SubmitOverlay(progress: upload),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildPreview() {
    final camera = _camera;
    return LayoutBuilder(
      builder: (context, constraints) => Semantics(
        label: 'Camera preview. Tap to focus, pinch to zoom.',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _focusAt(d, constraints.biggest),
          onScaleStart: (_) => _zoomAtStart = _zoom,
          onScaleUpdate: _zoomBy,
          child: camera != null && _ready
              ? _cover(camera, constraints.biggest)
              : const SizedBox.expand(),
        ),
      ),
    );
  }

  /// Full-bleed: the preview covers the screen and the overflow is cropped.
  Widget _cover(ScanCamera camera, Size viewport) {
    final size = coverSize(
      viewport,
      previewAspectFor(viewport, camera.previewAspectRatio),
    );
    return ClipRect(
      child: OverflowBox(
        minWidth: size.width,
        maxWidth: size.width,
        minHeight: size.height,
        maxHeight: size.height,
        child: camera.buildPreview(),
      ),
    );
  }

  /// Ignores step changes while a shot is in flight, so it lands on the step
  /// that was showing when the shutter was pressed.
  void Function(T) _unlessCapturing<T>(void Function(T) f) => (v) {
    if (!_capturing) f(v);
  };

  Widget _buildTopBar({required bool showTorch, bool showGallery = false}) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      child: Row(
        children: [
          IconButton(
            key: ScanScreen.closeKey,
            tooltip: 'Close',
            color: cs.onSurface,
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(LucideIcons.x),
          ),
          const Spacer(),
          if (showGallery)
            IconButton(
              key: ScanScreen.galleryKey,
              tooltip: 'Choose from photos',
              color: cs.onSurface,
              onPressed: _pickFromGallery,
              icon: const Icon(LucideIcons.images),
            ),
          if (showTorch)
            IconButton(
              key: ScanScreen.torchKey,
              tooltip: _torchOn ? 'Turn off torch' : 'Turn on torch',
              isSelected: _torchOn,
              color: cs.onSurface,
              onPressed: _toggleTorch,
              icon: Icon(_torchOn ? LucideIcons.zap : LucideIcons.zapOff),
            ),
        ],
      ),
    );
  }

  /// "Re-scanning {name}"; without a name when the plant is not in the view.
  Widget _buildRescanHeader(String uuid) {
    final cs = Theme.of(context).colorScheme;
    final name = ref
        .watch(myPlantsViewProvider.select((v) => v.plantById(uuid)))
        ?.commonName
        .trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      // Clamped like the title below, so 200 % text keeps the viewfinder.
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.5,
        child: Text(
          name == null || name.isEmpty
              ? 'Re-scanning a plant'
              : 'Re-scanning $name',
          key: ScanScreen.rescanHeaderKey,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.body.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _buildGuide(CaptureSessionState session) {
    final cs = Theme.of(context).colorScheme;
    final role = session.currentRole;
    final title = titleFor(role, session.mode);
    final prompt = promptFor(role, session.mode);
    final hasFlash = _ready && (_camera?.hasFlash ?? false);
    // The chip would only repeat the title; the frame shows the lock anyway.
    final showChip =
        hintCopy(_hint, hasFlash: hasFlash) != null || prompt != title;
    final fade = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Column(
      children: [
        _buildTopBar(showTorch: hasFlash, showGallery: true),
        if (widget.plantUuid != null) _buildRescanHeader(widget.plantUuid!),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Semantics(
            liveRegion: true,
            header: true,
            // Already display-sized: past 1.5x the title would crowd the
            // viewfinder off small screens. Chips and hints scale fully.
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.5,
              child: AnimatedSwitcher(
                duration: fade,
                child: Text(
                  title,
                  key: ValueKey(title),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.h2.copyWith(color: cs.onSurface),
                ),
              ),
            ),
          ),
        ),
        // The chip floats over the top of the frame, so it appearing or
        // going never resizes the viewfinder.
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xl,
                      vertical: AppSpacing.md,
                    ),
                    child: ViewfinderFrame(locked: _hint == FrameHint.good),
                  ),
                ),
              ),
              if (showChip)
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                    ),
                    child: HintChip(
                      hint: _hint,
                      prompt: prompt,
                      hasFlash: hasFlash,
                    ),
                  ),
                ),
            ],
          ),
        ),
        ShotTray(
          mode: session.mode,
          currentRole: role,
          shots: session.shots,
          onRetake: _unlessCapturing(_session.retake),
          onJump: _unlessCapturing(_session.jumpTo),
        ),
        const SizedBox(height: AppSpacing.sm),
        StepChips(
          mode: session.mode,
          currentRole: role,
          shotRoles: session.shots.keys.toSet(),
          modeChipKey: ScanScreen.modeChipKey,
          onJump: _unlessCapturing((CaptureRole r) {
            unawaited(HapticFeedback.selectionClick());
            _session.jumpTo(r);
          }),
          onSwitchMode: () {
            if (_capturing) return;
            unawaited(HapticFeedback.selectionClick());
            _session.setMode(
              session.mode == ScanMode.diagnose
                  ? ScanMode.identify
                  : ScanMode.diagnose,
            );
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        CaptureControls(
          // Done shows on every step (enabled after the required shot).
          // Skip is hidden on the last step, where skip() no-ops and it
          // would be a dead button.
          showSkip:
              session.isCurrentSkippable &&
              !session.hasShotForCurrent &&
              !session.isLastStep,
          canFinish: session.canFinish,
          shutterEnabled: _ready && !_capturing,
          onShutter: _shoot,
          onSkip: _session.skip,
          onDone: _finish,
          shutterKey: ScanScreen.shutterKey,
          skipKey: ScanScreen.skipKey,
          doneKey: ScanScreen.doneKey,
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  /// The running job instead of the camera: the pill's content, centred.
  Widget _buildStatus() {
    final phase = ref.watch(scanJobTrackerProvider.select((s) => s.phase));
    return Column(
      key: ScanScreen.statusViewKey,
      children: [
        _buildTopBar(showTorch: false),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              // Idle here means the server reported a scan we are not
              // tracking (409 without its id): it is still being checked.
              child: phase == TrackerPhase.idle
                  ? Text(
                      ScanJobPill.waitingCopy,
                      textAlign: TextAlign.center,
                      style: AppTypography.h3.copyWith(
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    )
                  : ScanJobStatusCard(onView: _viewFromStatus),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildError(ScanCameraError error) => Column(
    children: [
      _buildTopBar(showTorch: false),
      Expanded(
        child: CameraPermissionView(
          error: error,
          onOpenSettings: () => unawaited(openAppSettings()),
          onChooseFromPhotos: () => _pickFromGallery(finishWhenReady: true),
        ),
      ),
    ],
  );
}
