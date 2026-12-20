import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

// ignore: depend_on_referenced_packages
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/blog/models/blog_post.dart';
import 'package:plant_community_mobile/features/forum/models/forum_home.dart';
import 'package:plant_community_mobile/features/forum/models/forum_topic.dart';
import 'package:plant_community_mobile/features/home/home_page.dart';
import 'package:plant_community_mobile/features/home/home_providers.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/onboarding/onboarding_checklist_service.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/shared/widgets/api_image.dart';

import 'support/home_test_support.dart';

/// Renders the Home tab to PNGs at a phone's size, with the real fonts, for
/// looking at. Not a gate: it asserts nothing about pixels.
///
/// OFF by default. Run it deliberately:
///
///     HOME_STILLS=1 flutter test test/features/home/home_stills_test.dart
///
/// The PNGs go to `HOME_STILLS_OUT` (default: the project folder on the
/// external drive). Plant photos are read from `HOME_STILLS_PHOTOS` (default
/// `<out>/photos`) as `<name>.jpg`; a
/// missing file renders the no-photo tile, as the app does.
///
/// What a still does not show: the nav bar and the Identify button (they
/// belong to the shell), the blog post's cover image, and anything that
/// moves. The post here has no cover, so its card is the text one.
final bool _enabled = Platform.environment['HOME_STILLS'] == '1';
final String _out =
    Platform.environment['HOME_STILLS_OUT'] ??
    '/Volumes/U34Bolt/plant_id_community/tmp/home-stills';
final String _photos =
    Platform.environment['HOME_STILLS_PHOTOS'] ?? '$_out/photos';

const _api = 'https://api.test';
final _now = DateTime(2026, 12, 19, 9, 41);
DateTime _inDays(int n) => DateTime(2026, 12, 19 + n, 17);
String _photo(String name) => '$_api/media/$name.jpg';

/// Serves `<photos>/<name>.jpg` for any URL ending in that file name.
class _LocalPhotos extends Fake implements BaseCacheManager {
  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    final file = File('$_photos/${Uri.parse(url).pathSegments.last}');
    if (!file.existsSync()) return Stream.error(StateError('no photo'));
    return Stream.value(
      FileInfo(_fs.file(file.path), FileSource.Cache, DateTime(2099), url),
    );
  }
}

const _fs = LocalFileSystem();

class _NoChecklist extends OnboardingChecklistService {
  @override
  Future<OnboardingChecklist?> build() async => OnboardingChecklist.fromJson({
    'steps': [
      {'key': 'identify_plant', 'done': false},
      {'key': 'forum_post', 'done': false},
      {'key': 'save_topic', 'done': false},
      {'key': 'profile', 'done': false},
    ],
    'complete': false,
    'dismissed': false,
  });
}

final _plants = [
  plant(
    'monstera',
    common: 'Monstera',
    latin: 'Monstera deliciosa',
    photoUrl: _photo('monstera'),
    wateringDays: 9,
    tasks: [water(_inDays(0))],
  ),
  plant(
    'pothos',
    common: 'Golden pothos',
    latin: 'Epipremnum aureum',
    photoUrl: _photo('pothos'),
    wateringDays: 7,
    tasks: [water(_inDays(-2))],
  ),
  plant(
    'calathea',
    common: 'Calathea',
    latin: 'Goeppertia orbifolia',
    photoUrl: _photo('calathea'),
    status: 'diseased',
    source: 'scan',
    summary:
        'Brown, crisp edges on four leaves. Most likely dry air; the soil '
        'looked evenly moist.',
    tasks: [water(_inDays(2))],
  ),
  plant(
    'snake',
    common: 'Snake plant',
    latin: 'Dracaena trifasciata',
    photoUrl: _photo('snake'),
    tasks: [water(_inDays(4)), feed(_inDays(5))],
  ),
  // No photo.
  plant('jade', common: 'Jade plant', tasks: [water(_inDays(6))]),
  // No common name.
  plant(
    'raven',
    latin: "Zamioculcas zamiifolia 'Raven'",
    photoUrl: _photo('fiddle'),
    tasks: [water(_inDays(12))],
  ),
];

final _quiet = [
  for (final p in _plants)
    if (p.uuid != 'monstera' && p.uuid != 'pothos' && p.uuid != 'calathea') p,
  plant(
    'monstera',
    common: 'Monstera',
    latin: 'Monstera deliciosa',
    photoUrl: _photo('monstera'),
    wateringDays: 9,
    tasks: [water(_inDays(1))],
  ),
];

/// A collection kept from scans that were never photographed again: Latin
/// names, no photos, nothing due today.
final _noPhotos = [
  plant(
    'zz',
    latin: 'Zamioculcas zamiifolia',
    wateringDays: 14,
    tasks: [water(_inDays(1))],
  ),
  plant(
    'ficus',
    latin: 'Ficus lyrata',
    wateringDays: 7,
    tasks: [water(_inDays(2)), feed(_inDays(9))],
  ),
  plant(
    'spider',
    common: 'Spider plant',
    latin: 'Chlorophytum comosum',
    tasks: [water(_inDays(3))],
  ),
  plant('aloe', latin: 'Aloe vera', tasks: [water(_inDays(6))]),
];

const _post = BlogPostSummary(
  id: 7,
  slug: 'winter-watering',
  title: 'Why your plants want less water in winter',
  readingTime: 4,
);
const _thread = ForumRecentTopic(
  id: 31,
  slug: 'yellow',
  title: 'Lower leaves turning yellow after repotting',
  board: ForumTopicBoardRef(id: 2, slug: 'help', title: 'Plant help'),
  replyCount: 6,
);

typedef _State = ({
  String name,
  String? uid,
  MyPlantsView view,
  double scroll,
  double text,
});

final _states = <_State>[
  (name: 'today', uid: 'u1', view: viewOf(_plants, _now), scroll: 0, text: 1),
  (
    name: 'today-scrolled',
    uid: 'u1',
    view: viewOf(_plants, _now),
    scroll: 620,
    text: 1,
  ),
  (
    name: 'today-bottom',
    uid: 'u1',
    view: viewOf(_plants, _now),
    scroll: double.infinity,
    text: 1,
  ),
  (
    name: 'today-nothing-due',
    uid: 'u1',
    view: viewOf(_quiet, _now),
    scroll: 0,
    text: 1,
  ),
  (
    name: 'quiet-no-photos',
    uid: 'u1',
    view: viewOf(_noPhotos, _now),
    scroll: 0,
    text: 1,
  ),
  (
    name: 'quiet-no-photos-text-1.5',
    uid: 'u1',
    view: viewOf(_noPhotos, _now),
    scroll: 0,
    text: 1.5,
  ),
  (
    name: 'today-scrolled-text-1.5',
    uid: 'u1',
    view: viewOf(_plants, _now),
    scroll: 900,
    text: 1.5,
  ),
  (
    name: 'new-signed-in',
    uid: 'u1',
    view: viewOf([], _now),
    scroll: 0,
    text: 1,
  ),
  (
    name: 'new-signed-out',
    uid: null,
    view: viewOf([], _now),
    scroll: 0,
    text: 1,
  ),
  (
    name: 'loading',
    uid: 'u1',
    view: viewOf([], _now, loaded: false),
    scroll: 0,
    text: 1,
  ),
  (
    name: 'load-error',
    uid: 'u1',
    view: viewOf([], _now, loaded: false, error: Exception('offline')),
    scroll: 0,
    text: 1,
  ),
];

Future<void> _loadFonts() async {
  final packages =
      (jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
              as Map<String, dynamic>)['packages']
          as List<dynamic>;
  final lucide = Uri.parse(
    (packages.firstWhere((p) => p['name'] == 'lucide_icons_flutter')
            as Map<String, dynamic>)['rootUri']
        as String,
  ).toFilePath();
  for (final (family, paths) in [
    ('BricolageGrotesque', ['assets/fonts/BricolageGrotesque-SemiBold.ttf']),
    (
      'AtkinsonHyperlegibleNext',
      [
        'assets/fonts/AtkinsonHyperlegibleNext-Regular.ttf',
        'assets/fonts/AtkinsonHyperlegibleNext-Medium.ttf',
        'assets/fonts/AtkinsonHyperlegibleNext-SemiBold.ttf',
      ],
    ),
    (
      'AtkinsonHyperlegibleMono',
      ['assets/fonts/AtkinsonHyperlegibleMono-Regular.ttf'],
    ),
    // A package's font resolves as `packages/<pkg>/<family>`.
    ('packages/lucide_icons_flutter/Lucide', ['$lucide/assets/lucide.ttf']),
  ]) {
    final loader = FontLoader(family);
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      loader.addFont(file.readAsBytes().then((b) => ByteData.view(b.buffer)));
    }
    await loader.load();
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    if (_enabled) await _loadFonts();
  });

  for (final brightness in Brightness.values) {
    for (final s in _states) {
      testWidgets('${s.name} ${brightness.name}', skip: !_enabled, (
        tester,
      ) async {
        tester.view.physicalSize = const Size(393 * 3, 852 * 3);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        // Tests draw shadows as solid blocks by default; a still should
        // show what the phone shows.
        debugDisableShadows = false;
        FlutterSecureStorage.setMockInitialValues({});
        // Each still decodes its own photos: no half-shared cache.
        imageCache.clear();
        imageCache.clearLiveImages();
        final boundary = GlobalKey();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              currentUserIdProvider.overrideWithValue(s.uid),
              apiServiceProvider.overrideWithValue(
                ApiService(baseUrl: _api, authToken: 'still'),
              ),
              privatePhotoCacheProvider.overrideWithValue(_LocalPhotos()),
              myPlantsViewProvider.overrideWithValue(s.view),
              myPlantsClockProvider.overrideWithValue(() => _now),
              homeDisplayNameProvider.overrideWithValue(
                s.uid == null ? null : 'Will',
              ),
              homeLatestPostProvider.overrideWith((ref) async => _post),
              homeThreadProvider.overrideWith((ref) async => _thread),
              scanAllowanceProvider.overrideWith(
                (ref) async => s.uid == null ? null : allowanceOf(),
              ),
              onboardingChecklistServiceProvider.overrideWith(_NoChecklist.new),
            ],
            child: RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: AppTheme.build(brightness, AppDensity.cozy),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(s.text)),
                  child: child!,
                ),
                home: HomePage(now: () => _now),
              ),
            ),
          ),
        );
        // Photos decode on real time, not the test clock.
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)),
          );
          await tester.pump(const Duration(milliseconds: 300));
        }
        // Past the photo fade-in and the screen's own cross-fade.
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        if (s.scroll > 0) {
          final position = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position;
          position.jumpTo(
            s.scroll.clamp(0, position.maxScrollExtent).toDouble(),
          );
          await tester.pump();
        }
        expect(tester.takeException(), isNull);

        await tester.runAsync(() async {
          final render =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await render.toImage(pixelRatio: 3);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          Directory(_out).createSync(recursive: true);
          File(
            '$_out/${s.name}-${brightness.name}.png',
          ).writeAsBytesSync(bytes!.buffer.asUint8List());
        });
        // Back before the test ends: the framework checks it.
        debugDisableShadows = true;
      });
    }
  }
}
