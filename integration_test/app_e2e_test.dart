// End-to-end tests against a real Audiobookshelf server.
//
// Run with tool/e2e.sh (it passes the server URL and credentials as
// --dart-define values read from tool/abs_test_server/.env).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:abs_wear/app/app.dart';
import 'package:abs_wear/l10n/l10n.dart';
import 'package:abs_wear/library/view/browse_page.dart';
import 'package:abs_wear/library/view/downloads_page.dart';
import 'package:abs_wear/library/view/library_page.dart';
import 'package:abs_wear/player/player.dart';
import 'package:abs_wear/player/view/headphone_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const absUrl = String.fromEnvironment('ABS_URL');
const absUser = String.fromEnvironment('ABS_TEST_USER');
const absPassword = String.fromEnvironment('ABS_TEST_PASSWORD');

/// Pumps frames until [finder] matches or [timeout] passes. Avoids
/// pumpAndSettle, which never settles while scrolling text or spinners
/// animate.
Future<void> pumpUntil(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TimeoutException('Timed out waiting for $finder', timeout);
}

/// Taps Play and, if the headphone prompt asks, picks the watch speaker.
Future<void> tapPlay(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.play_arrow));
  final speaker = find.byTooltip('Play on the watch speaker');
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (speaker.evaluate().isNotEmpty) {
      await tester.tap(speaker);
      await tester.pump(const Duration(milliseconds: 500));
      return;
    }
    // Playing or loading: no prompt (headphones, or speaker already picked).
    if (find.byIcon(Icons.play_arrow).evaluate().isEmpty) return;
  }
}

/// Keeps pumping frames for [duration] (animations need real frames).
Future<void> pumpFor(WidgetTester tester, Duration duration) async {
  final end = DateTime.now().add(duration);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The seeded books the tests use (the server may also hold bulk books
/// from generate_bulk.sh for paging tests).
const testTitles = {'Single File Book', 'Multi File Book', 'No Chapters Book'};

/// Puts the test books back at 25% so each test starts from the same
/// server state (tests start sessions and sync progress).
Future<void> resetServerProgress() async {
  final login = await http.post(
    Uri.parse('$absUrl/login'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'username': absUser, 'password': absPassword}),
  );
  final user = (jsonDecode(login.body) as Map<String, dynamic>)['user'];
  final token = (user as Map<String, dynamic>)['accessToken'] as String;
  final headers = {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
  };
  final libs = await http.get(
    Uri.parse('$absUrl/api/libraries'),
    headers: headers,
  );
  final libraries =
      (jsonDecode(libs.body) as Map<String, dynamic>)['libraries'] as List;
  for (final lib in libraries.cast<Map<String, dynamic>>()) {
    final items = await http.get(
      Uri.parse(
        '$absUrl/api/libraries/${lib['id']}/items?limit=5000&minified=1',
      ),
      headers: headers,
    );
    final results =
        (jsonDecode(items.body) as Map<String, dynamic>)['results'] as List;
    for (final item in results.cast<Map<String, dynamic>>()) {
      final media = item['media'] as Map<String, dynamic>;
      final title = (media['metadata'] as Map<String, dynamic>)['title'];
      if (!testTitles.contains(title)) continue;
      final duration = (media['duration'] as num).toDouble();
      await http.patch(
        Uri.parse('$absUrl/api/me/progress/${item['id']}'),
        headers: headers,
        body: jsonEncode({
          'duration': duration,
          'currentTime': (duration * 0.25).roundToDouble(),
          'progress': 0.25,
          'isFinished': false,
        }),
      );
    }
  }
}

/// Current server-side progress (seconds) of the book titled [title].
Future<double> serverProgress(String title) async {
  final login = await http.post(
    Uri.parse('$absUrl/login'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'username': absUser, 'password': absPassword}),
  );
  final user =
      (jsonDecode(login.body) as Map<String, dynamic>)['user']
          as Map<String, dynamic>;
  final headers = {'Authorization': 'Bearer ${user['accessToken']}'};
  final me = await http.get(Uri.parse('$absUrl/api/me'), headers: headers);
  final progress =
      (jsonDecode(me.body) as Map<String, dynamic>)['mediaProgress'] as List;
  for (final p in progress.cast<Map<String, dynamic>>()) {
    final item = await http.get(
      Uri.parse('$absUrl/api/items/${p['libraryItemId']}'),
      headers: headers,
    );
    final media =
        (jsonDecode(item.body) as Map<String, dynamic>)['media']
            as Map<String, dynamic>;
    final meta = media['metadata'] as Map<String, dynamic>;
    if (meta['title'] == title) return (p['currentTime'] as num).toDouble();
  }
  return -1;
}

/// The library item id of the book titled [title].
Future<String> itemId(String title) async {
  final login = await http.post(
    Uri.parse('$absUrl/login'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'username': absUser, 'password': absPassword}),
  );
  final user =
      (jsonDecode(login.body) as Map<String, dynamic>)['user']
          as Map<String, dynamic>;
  final headers = {'Authorization': 'Bearer ${user['accessToken']}'};
  final me = await http.get(Uri.parse('$absUrl/api/me'), headers: headers);
  final progress =
      (jsonDecode(me.body) as Map<String, dynamic>)['mediaProgress'] as List;
  for (final p in progress.cast<Map<String, dynamic>>()) {
    final id = p['libraryItemId'] as String;
    final item = await http.get(
      Uri.parse('$absUrl/api/items/$id'),
      headers: headers,
    );
    final media =
        (jsonDecode(item.body) as Map<String, dynamic>)['media']
            as Map<String, dynamic>;
    if ((media['metadata'] as Map<String, dynamic>)['title'] == title) {
      return id;
    }
  }
  throw StateError('$title not found');
}

/// The library's size and the title at [index] (0-based, clamped) in the
/// browser's A-Z order.
Future<(int, String)> bookAt(int index) async {
  final login = await http.post(
    Uri.parse('$absUrl/login'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'username': absUser, 'password': absPassword}),
  );
  final user =
      (jsonDecode(login.body) as Map<String, dynamic>)['user']
          as Map<String, dynamic>;
  final headers = {'Authorization': 'Bearer ${user['accessToken']}'};
  final libs = await http.get(
    Uri.parse('$absUrl/api/libraries'),
    headers: headers,
  );
  final lib =
      ((jsonDecode(libs.body) as Map<String, dynamic>)['libraries'] as List)
              .first
          as Map<String, dynamic>;
  Future<Map<String, dynamic>> page(int i) async =>
      jsonDecode(
            (await http.get(
              Uri.parse(
                '$absUrl/api/libraries/${lib['id']}/items?limit=1&page=$i'
                '&sort=media.metadata.title&minified=1',
              ),
              headers: headers,
            )).body,
          )
          as Map<String, dynamic>;
  final total = ((await page(0))['total'] as num).toInt();
  final item =
      ((await page(index.clamp(0, total - 1)))['results'] as List).first
          as Map<String, dynamic>;
  final media = item['media'] as Map<String, dynamic>;
  return (
    total,
    (media['metadata'] as Map<String, dynamic>)['title'] as String,
  );
}

/// Logs in the test user for direct API calls.
Future<Map<String, String>> apiHeaders() async {
  final login = await http.post(
    Uri.parse('$absUrl/login'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({'username': absUser, 'password': absPassword}),
  );
  final user =
      (jsonDecode(login.body) as Map<String, dynamic>)['user']
          as Map<String, dynamic>;
  return {
    'Authorization': 'Bearer ${user['accessToken']}',
    'Content-Type': 'application/json',
  };
}

/// The seeded podcast's id and its episode ids by title.
Future<(String, Map<String, String>)> podcastEpisodes() async {
  final headers = await apiHeaders();
  final libs = await http.get(
    Uri.parse('$absUrl/api/libraries'),
    headers: headers,
  );
  final library =
      ((jsonDecode(libs.body) as Map<String, dynamic>)['libraries'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((l) => l['name'] == 'Test Podcasts');
  final items = await http.get(
    Uri.parse('$absUrl/api/libraries/${library['id']}/items?limit=5'),
    headers: headers,
  );
  final podcastId =
      (((jsonDecode(items.body) as Map<String, dynamic>)['results'] as List)
                  .first
              as Map<String, dynamic>)['id']
          as String;
  final item = await http.get(
    Uri.parse('$absUrl/api/items/$podcastId?expanded=1'),
    headers: headers,
  );
  final media =
      (jsonDecode(item.body) as Map<String, dynamic>)['media']
          as Map<String, dynamic>;
  return (
    podcastId,
    {
      for (final e in (media['episodes'] as List).cast<Map<String, dynamic>>())
        e['title'] as String: e['id'] as String,
    },
  );
}

/// Only Episode 1 in progress (5 s of 30 s), like the seed script.
Future<void> resetEpisodeProgress() async {
  final headers = await apiHeaders();
  final (podcastId, episodes) = await podcastEpisodes();
  final me = await http.get(Uri.parse('$absUrl/api/me'), headers: headers);
  final progress =
      (jsonDecode(me.body) as Map<String, dynamic>)['mediaProgress'] as List;
  for (final p in progress.cast<Map<String, dynamic>>()) {
    if (p['libraryItemId'] == podcastId) {
      await http.delete(
        Uri.parse('$absUrl/api/me/progress/${p['id']}'),
        headers: headers,
      );
    }
  }
  await http.patch(
    Uri.parse('$absUrl/api/me/progress/$podcastId/${episodes['Episode 1']}'),
    headers: headers,
    body: jsonEncode({
      'duration': 30,
      'currentTime': 5,
      'progress': 5 / 30,
      'isFinished': false,
    }),
  );
}

/// Server-side position (seconds) of the episode titled [title].
Future<double> episodeProgress(String title) async {
  final headers = await apiHeaders();
  final (podcastId, episodes) = await podcastEpisodes();
  final response = await http.get(
    Uri.parse('$absUrl/api/me/progress/$podcastId/${episodes[title]}'),
    headers: headers,
  );
  if (response.statusCode != 200) return -1;
  return ((jsonDecode(response.body) as Map<String, dynamic>)['currentTime']
          as num)
      .toDouble();
}

/// [title] on the library's shelf, not on the now-playing card.
Finder shelf(String title) => find.byElementPredicate(
  (e) =>
      e.widget is Text &&
      (e.widget as Text).data == title &&
      e.findAncestorWidgetOfExactType<NowPlayingCard>() == null,
  description: '"$title" on the shelf',
);

/// The now-playing card on the library page.
final Finder nowPlayingCard = find.byType(NowPlayingCard);

/// [matching] inside the now-playing card.
Finder onCard(Finder matching) =>
    find.descendant(of: nowPlayingCard, matching: matching);

/// Pumps frames until [finder] matches nothing, or [timeout] passes.
Future<void> pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (finder.evaluate().isEmpty) return;
  }
  throw TimeoutException('Timed out waiting for $finder to go', timeout);
}

/// Scrolls [finder] into view (watch screens are tiny) and taps it.
Future<void> scrollAndTap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(finder);
}

/// Enters the server on the first login screen and taps "Next".
Future<void> enterServer(WidgetTester tester, String url) async {
  await tester.pumpWidget(const App());
  await pumpUntil(tester, find.text('Next'));
  await tester.enterText(find.widgetWithText(TextFormField, 'Server URL'), url);
  await scrollAndTap(tester, find.text('Next'));
}

Future<void> logInAndOpenLibrary(WidgetTester tester) async {
  await enterServer(tester, absUrl);
  // The test server offers passwords and SSO.
  await pumpUntil(tester, find.text('Login with password'));
  await scrollAndTap(tester, find.text('Login with password'));
  // One question per screen: the username, then the password.
  await pumpUntil(tester, find.widgetWithText(TextFormField, 'Username'));
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Username'),
    absUser,
  );
  await scrollAndTap(tester, find.text('Next'));
  await pumpUntil(tester, find.widgetWithText(TextFormField, 'Password'));
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Password'),
    absPassword,
  );
  await scrollAndTap(tester, find.text('Login'));
  await pumpUntil(tester, find.text('Hello $absUser'));

  await scrollAndTap(tester, find.widgetWithText(ElevatedButton, 'Library'));
  await pumpUntil(tester, find.text('Single File Book'));
  // A saved shelf shows first; wait for the server's (it may reorder).
  await pumpUntil(tester, find.byIcon(Icons.refresh));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    assert(absUrl.isNotEmpty, 'Pass ABS_URL via --dart-define');
    await JustAudioBackground.init(
      androidNotificationChannelId: 'dev.koit.abs_wear.channel.audio',
      androidNotificationChannelName: 'Audio playback',
      androidNotificationOngoing: true,
    );
  });

  /// The book and downloads outlive their pages: none may leak into a test.
  Future<void> stopPlaybackAndDownloads() async {
    await NowPlaying.instance.stop();
    await DownloadManager.instance.cancelAll();
  }

  setUp(() async {
    await stopPlaybackAndDownloads();
    // Start every test logged out.
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await resetServerProgress();
    // Each test starts as a fresh app: the speaker choice is forgotten.
    resetHeadphonePrompt();
  });

  tearDown(stopPlaybackAndDownloads);

  testWidgets('backing out keeps the book open, and closing keeps progress', (
    tester,
  ) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.textContaining('Chapter One'));
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, find.text('Continue Listening'));

    // The book stays open, paused, on the now-playing card.
    await pumpUntil(tester, onCard(find.text('Single File Book')));
    expect(onCard(find.byTooltip('Play')), findsOneWidget);
    await pumpFor(tester, const Duration(seconds: 1));
    expect(await serverProgress('Single File Book'), closeTo(45, 1));

    // Closing it (as opening another book does) saves the same position.
    await tester.runAsync(NowPlaying.instance.stop);
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(nowPlayingCard, findsNothing);
    expect(await serverProgress('Single File Book'), closeTo(45, 1));
    await pumpUntil(tester, find.byIcon(Icons.refresh));
    await scrollAndTap(tester, shelf('Single File Book'));
    // Still 45s in (Chapter One), not reset to 0 -> 00:00:15 left.
    await pumpUntil(tester, find.text('00:00:15'));
  });

  testWidgets('playback goes on after leaving the player', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tapPlay(tester);
    await pumpUntil(tester, find.text('00:00:13'));
    final controller = NowPlaying.instance.controller!;

    await tester.binding.handlePopRoute();
    await pumpUntil(tester, onCard(find.byTooltip('Pause')));
    // Still playing: the position moves on with the player closed.
    final before = controller.bookPosition;
    await pumpFor(tester, const Duration(seconds: 2));
    expect(controller.bookPosition, greaterThan(before + 1));

    // Pause and play from the card.
    await scrollAndTap(tester, onCard(find.byTooltip('Pause')));
    await pumpUntil(tester, onCard(find.byTooltip('Play')));
    expect(controller.player.playing, isFalse);
    await scrollAndTap(tester, onCard(find.byTooltip('Play')));
    await pumpUntil(tester, onCard(find.byTooltip('Pause')));
    await scrollAndTap(tester, onCard(find.byTooltip('Pause')));
    await pumpUntil(tester, onCard(find.byTooltip('Play')));
    final paused = controller.bookPosition;

    // The card reopens the same book where it was, without a new session.
    await scrollAndTap(tester, onCard(find.text('Single File Book')));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await pumpUntil(tester, find.textContaining('Chapter One'));
    expect(NowPlaying.instance.controller, same(controller));
    expect(controller.bookPosition, closeTo(paused, 0.5));
  });

  testWidgets('rejects a URL without a scheme', (tester) async {
    await enterServer(tester, 'abs.example.com');
    await pumpFor(tester, const Duration(seconds: 2));
    // Still on the server screen; an uncaught error would fail the test.
    expect(find.text('Next'), findsOneWidget);
    expect(find.text('Login with password'), findsNothing);
  });

  /// Starts an SSO login (Authentik on the test server) and answers the
  /// username screen.
  Future<void> startSso(WidgetTester tester) async {
    await enterServer(tester, absUrl);
    // The server's own label for its SSO button.
    await pumpUntil(tester, find.text('Login with Authentik'));
    await scrollAndTap(tester, find.text('Login with Authentik'));
    await pumpUntil(tester, find.text('Next'));
    expect(find.text('Authentik'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Username'),
      absUser,
    );
    await scrollAndTap(tester, find.text('Next'));
    await pumpUntil(tester, find.widgetWithText(TextFormField, 'Password'));
  }

  testWidgets('logs in with SSO and opens the library', (tester) async {
    await startSso(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password'),
      absPassword,
    );
    await scrollAndTap(tester, find.text('Next'));
    // Authentik asks for consent once per user, then remembers it.
    final allow = find.text('Allow');
    final hello = find.text('Hello $absUser');
    await pumpUntil(
      tester,
      find.byWidgetPredicate(
        (w) => w is Text && (w.data == 'Allow' || w.data == 'Hello $absUser'),
      ),
    );
    if (allow.evaluate().isNotEmpty) await scrollAndTap(tester, allow);
    await pumpUntil(tester, hello);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('username'), absUser);

    await scrollAndTap(tester, find.widgetWithText(ElevatedButton, 'Library'));
    await pumpUntil(tester, find.text('Single File Book'));
  });

  testWidgets('SSO asks again after a wrong password', (tester) async {
    await startSso(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password'),
      'not-the-password',
    );
    await scrollAndTap(tester, find.text('Next'));
    await pumpUntil(tester, find.text('Wrong username or password.'));
    await scrollAndTap(tester, find.text('Back'));
    await pumpUntil(tester, find.text('Login with Authentik'));
  });

  testWidgets('an expired token returns to the login form', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('serverUrl', absUrl);
    await prefs.setString('username', absUser);
    await prefs.setString('token', 'revoked-token');
    await prefs.setString('defaultLibraryId', 'any');
    await tester.pumpWidget(const App());
    await pumpUntil(tester, find.text('Hello $absUser'));
    await scrollAndTap(tester, find.widgetWithText(ElevatedButton, 'Library'));
    // The 401 pops the library and clears the token.
    await pumpUntil(tester, find.text('Next'));
    expect(prefs.getString('token'), isNull);
  });

  testWidgets('browses the whole library page by page', (tester) async {
    await logInAndOpenLibrary(tester);
    // Pick a title a few pages in (30 per page), whatever the library size.
    final (total, title) = await bookAt(150);
    await scrollAndTap(tester, find.text('All books'));
    await pumpUntil(tester, find.text('$total books'));
    // Scroll down until the title shows; pages load on the way.
    for (var i = 0; i < 400 && find.text(title).evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text(title), findsOneWidget);
  });

  testWidgets('logs in and lists Continue Listening', (tester) async {
    await logInAndOpenLibrary(tester);

    expect(find.text('Single File Book'), findsOneWidget);
    expect(find.text('Multi File Book'), findsOneWidget);
    expect(find.text('No Chapters Book'), findsOneWidget);
  });

  testWidgets('opens a single-file book and plays it', (tester) async {
    await logInAndOpenLibrary(tester);

    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));

    await tapPlay(tester);
    await pumpUntil(tester, find.byIcon(Icons.pause));
    // Seeded progress is 45s, inside "Chapter One" (0-60s). Titles use
    // TextScroll, which repeats overflowing text, so match on a substring.
    await pumpUntil(tester, find.textContaining('Chapter One'));
    expect(find.textContaining('Single File Book'), findsWidgets);
    // The pause icon shows optimistically; audio really plays only if the
    // position moves (15s left at the seeded 45s).
    await pumpUntil(tester, find.text('00:00:12'));

    // Pausing saves progress right away, without waiting for the timer.
    await tester.tap(find.byIcon(Icons.pause));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await pumpFor(tester, const Duration(seconds: 2));
    expect(await serverProgress('Single File Book'), greaterThan(47));
  });

  testWidgets('Play without headphones asks once per session', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    // The emulator has no Bluetooth headphones.
    await tester.tap(find.byIcon(Icons.play_arrow));
    await pumpUntil(tester, find.text('No headphones connected.'));
    expect(find.byTooltip('Connect headphones'), findsOneWidget);
    await tester.tap(find.byTooltip('Play on the watch speaker'));
    await pumpUntil(tester, find.byIcon(Icons.pause));
    await tester.tap(find.byIcon(Icons.pause));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    // The speaker choice is remembered.
    await tester.tap(find.byIcon(Icons.play_arrow));
    await pumpUntil(tester, find.byIcon(Icons.pause));
    expect(find.text('No headphones connected.'), findsNothing);
    await tester.tap(find.byIcon(Icons.pause));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
  });

  testWidgets('Play on the now-playing card asks for headphones too', (
    tester,
  ) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.textContaining('Chapter One'));
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, onCard(find.byTooltip('Play')));
    await scrollAndTap(tester, onCard(find.byTooltip('Play')));
    await pumpUntil(tester, find.text('No headphones connected.'));
    await tester.tap(find.byTooltip('Play on the watch speaker'));
    await pumpUntil(tester, onCard(find.byTooltip('Pause')));
    await scrollAndTap(tester, onCard(find.byTooltip('Pause')));
    await pumpUntil(tester, onCard(find.byTooltip('Play')));
  });

  testWidgets('shows title and chapter before playback starts', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.textContaining('Chapter One'));
  });

  testWidgets('multi-file book keeps playing past the first file', (
    tester,
  ) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Multi File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    // Part 1 is 0-45s; skipping to the next chapter must land in Part 2,
    // which lives in the second audio file.
    await pumpUntil(tester, find.textContaining('Part 1'));
    await tester.tap(find.byIcon(Icons.skip_next));
    await pumpUntil(tester, find.textContaining('Part 2'));
    await tester.tap(find.byIcon(Icons.skip_next));
    await pumpUntil(tester, find.textContaining('Part 3'));

    await tapPlay(tester);
    await pumpUntil(tester, find.byIcon(Icons.pause));
  });

  testWidgets('multi-file book plays across a file boundary', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Multi File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    // Seeded at 34s in Part 1 (file 1 ends at 45s). Playing on must reach
    // Part 2 in the second file by itself.
    await pumpUntil(tester, find.textContaining('Part 1'));
    await tapPlay(tester);
    await pumpUntil(tester, find.textContaining('Part 2'));
    expect(find.byIcon(Icons.pause), findsOneWidget);
  });

  testWidgets('a downloaded book plays without the server', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('No Chapters Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.byIcon(Icons.download_rounded));
    await scrollAndTap(tester, find.byIcon(Icons.download_rounded));
    await pumpUntil(tester, find.byIcon(Icons.download_done_rounded));
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, find.text('Continue Listening'));
    await pumpFor(tester, const Duration(seconds: 2));

    // The library lists it under Downloads.
    await pumpUntil(tester, find.text('Downloads'));
    await scrollAndTap(tester, find.text('Downloads'));
    final inDownloads = find.descendant(
      of: find.byType(DownloadsPage),
      matching: find.text('No Chapters Book'),
    );
    await pumpUntil(tester, inDownloads);
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, find.text('Continue Listening'));
    await pumpFor(tester, const Duration(seconds: 1));

    // Same book, but the server can't be reached (connection refused).
    final id = await itemId('No Chapters Book');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PlayerPage(
          libraryItemId: id,
          serverUrl: 'http://127.0.0.1:9',
          token: 'offline',
          user: absUser,
        ),
      ),
    );
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    // Seeded at 25% of 10 min = 150 s; 450 s left (no chapters).
    await pumpUntil(tester, find.text('00:07:30'));
    await tapPlay(tester);
    await pumpUntil(tester, find.text('00:07:27'));

    // Offline the files are all the player has: delete is disabled.
    await tester.tap(find.byIcon(Icons.pause));
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.byIcon(Icons.delete_forever_rounded));
    final delete = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.delete_forever_rounded),
        matching: find.byType(IconButton),
      ),
    );
    expect(delete.onPressed, isNull);

    // Clean up the download for the other tests: close the player, then
    // remove its files.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await NowPlaying.instance.stop();
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/$id');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
  });

  testWidgets('downloads a multi-file book with progress', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Multi File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));

    // Play a few seconds past the seeded 34s position.
    await tapPlay(tester);
    await pumpUntil(tester, find.byIcon(Icons.pause));
    await pumpFor(tester, const Duration(seconds: 6));

    // Swipe to the controls page.
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.byIcon(Icons.download_rounded));

    await scrollAndTap(tester, find.byIcon(Icons.download_rounded));
    await pumpUntil(tester, find.byIcon(Icons.download_done_rounded));

    // Reloading sources after the download must not rewind progress.
    await pumpFor(tester, const Duration(seconds: 1));
    expect(await serverProgress('Multi File Book'), greaterThan(36));

    // Deleting asks first.
    await scrollAndTap(tester, find.byIcon(Icons.delete_forever_rounded));
    await pumpUntil(tester, find.byIcon(Icons.check_rounded));
    await tester.tap(find.byIcon(Icons.check_rounded));
    await pumpUntil(tester, find.byIcon(Icons.download_rounded));
    expect(find.byIcon(Icons.delete_forever_rounded), findsNothing);
  });

  testWidgets('a download goes on after leaving the player', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Multi File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.byIcon(Icons.download_rounded));
    await scrollAndTap(tester, find.byIcon(Icons.download_rounded));
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(DownloadManager.instance.jobs, hasLength(1));

    // A back swipe right away leaves the download running.
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, find.text('Continue Listening'));
    await pumpUntil(tester, find.text('Downloads'));
    await scrollAndTap(tester, find.text('Downloads'));
    final inDownloads = find.descendant(
      of: find.byType(DownloadsPage),
      matching: find.text('Multi File Book'),
    );
    await pumpUntil(tester, inDownloads);
    // Finished, not canceled: the progress ring goes and the book is listed.
    await pumpUntilGone(tester, find.byTooltip('Cancel download'));
    expect(DownloadManager.instance.jobs, isEmpty);
    await pumpUntil(tester, inDownloads);

    // Clean up the download for the other tests.
    await tester.tap(inDownloads);
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.byIcon(Icons.delete_forever_rounded));
    await scrollAndTap(tester, find.byIcon(Icons.delete_forever_rounded));
    await pumpUntil(tester, find.byIcon(Icons.check_rounded));
    await tester.tap(find.byIcon(Icons.check_rounded));
    await pumpUntil(tester, find.byIcon(Icons.download_rounded));
  });

  testWidgets('switches to the podcast library and plays episodes', (
    tester,
  ) async {
    await resetEpisodeProgress();
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, find.text('Libraries'));
    await pumpUntil(tester, find.text('Test Podcasts'));
    await tester.tap(find.text('Test Podcasts'));

    // Continue Listening lists the episode in progress, not the podcast.
    await pumpUntil(tester, find.text('Episode 1'));
    await pumpUntil(tester, find.byIcon(Icons.refresh));
    expect(find.text('All podcasts'), findsOneWidget);
    await scrollAndTap(tester, shelf('Episode 1'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    // 5 s into a 30 s episode.
    await pumpUntil(tester, find.text('00:00:25'));
    await tapPlay(tester);
    await pumpUntil(tester, find.text('00:00:22'));
    await tester.tap(find.byIcon(Icons.pause));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await pumpFor(tester, const Duration(seconds: 2));
    expect(await episodeProgress('Episode 1'), greaterThan(7));

    // Another episode from the podcast's episode list.
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, find.text('All podcasts'));
    await pumpFor(tester, const Duration(seconds: 1));
    await scrollAndTap(tester, find.text('All podcasts'));
    // The library page below also shows the podcast's name.
    final inList = find.descendant(
      of: find.byType(BrowsePage),
      matching: find.text('Test Podcast'),
    );
    await pumpUntil(tester, inList);
    await tester.tap(inList);
    await pumpUntil(tester, find.text('Episode 2'));
    // Episode 1's progress (about 8 s of 30 s) shows in the list.
    await pumpUntil(tester, find.textContaining('%'));
    await tester.tap(find.text('Episode 2'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await pumpUntil(tester, find.text('00:00:30'));
    expect(find.textContaining('Episode 2'), findsWidgets);
    await tapPlay(tester);
    // Well past 2 s, so the saved position clears the check below.
    await pumpUntil(tester, find.text('00:00:25'));
    await tester.tap(find.byIcon(Icons.pause));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await pumpFor(tester, const Duration(seconds: 2));
    expect(await episodeProgress('Episode 2'), greaterThan(2));
    // Episode 1 kept its own position.
    expect(await episodeProgress('Episode 1'), greaterThan(7));
  });

  testWidgets('sets playback speed and a sleep timer', (tester) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.text('1x'));

    await scrollAndTap(tester, find.byTooltip('Faster'));
    await pumpUntil(tester, find.text('1.25x'));
    await scrollAndTap(tester, find.byTooltip('Faster'));
    await pumpUntil(tester, find.text('1.5x'));

    await scrollAndTap(tester, find.text('Off'));
    await pumpUntil(tester, find.text('15:00'));
    await tester.tap(find.text('15:00'));
    await pumpUntil(tester, find.text('30:00'));

    // Pulling down at the top of the controls goes back to the player,
    // even though the controls page scrolls.
    for (
      var i = 0;
      i < 4 && find.byIcon(Icons.play_arrow).hitTestable().evaluate().isEmpty;
      i++
    ) {
      // A fixed label: the timer's text counts down. Gone once the page
      // has switched back.
      final handle = find.text('Speed');
      if (handle.evaluate().isEmpty) break;
      await tester.drag(handle, const Offset(0, 250));
      await pumpFor(tester, const Duration(milliseconds: 600));
    }
    await pumpUntil(tester, find.byIcon(Icons.play_arrow).hitTestable());

    // The speed is kept for the next book.
    await tester.binding.handlePopRoute();
    await pumpUntil(tester, find.text('Continue Listening'));
    await pumpFor(tester, const Duration(seconds: 1));
    await scrollAndTap(tester, shelf('Multi File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tester.fling(find.byType(PageView), const Offset(0, -300), 1000);
    await pumpUntil(tester, find.text('1.5x'));
    // A new book starts without a sleep timer.
    expect(find.text('Off'), findsOneWidget);
  });

  testWidgets('ambient mode shows a dimmed player and keeps playing', (
    tester,
  ) async {
    await logInAndOpenLibrary(tester);
    await scrollAndTap(tester, shelf('Single File Book'));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
    await tapPlay(tester);
    await pumpUntil(tester, find.text('00:00:13'));

    // The same message MainActivity sends when the watch dims.
    await tester.runAsync(
      () => simulateAmbientCall('onEnterAmbient', {'burnInProtection': true}),
    );
    await tester.pump();
    // No buttons; minutes-only time left; title and chapter stay; the
    // dimmed (black) theme is on.
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.textContaining('Chapter One'), findsWidgets);
    expect(
      Theme.of(tester.element(find.text('00:00'))).colorScheme.surface,
      Colors.black,
    );
    // Burn-in protection shifts the content on each ambient update.
    Offset shift() {
      final transform = tester.widget<Transform>(
        find
            .ancestor(of: find.text('00:00'), matching: find.byType(Transform))
            .first,
      );
      final t = transform.transform.getTranslation();
      return Offset(t.x, t.y);
    }

    final before = shift();
    await tester.runAsync(() => simulateAmbientCall('onUpdateAmbient'));
    await tester.pump();
    expect(shift(), isNot(before));

    // Audio keeps playing while dimmed: about 3 s pass, so time left drops
    // from 13-14 s to at most 11 s (a stall would leave it near 13).
    await pumpFor(tester, const Duration(seconds: 3));
    await tester.runAsync(() => simulateAmbientCall('onExitAmbient'));
    await tester.pump();
    final controller = tester
        .widget<PlayerViewPage>(find.byType(PlayerViewPage))
        .playerController;
    expect(controller.timeLeft.inSeconds, inInclusiveRange(1, 11));
    await pumpUntil(tester, find.byIcon(Icons.pause));
    await tester.tap(find.byIcon(Icons.pause));
    await pumpUntil(tester, find.byIcon(Icons.play_arrow));
  });
}

/// Delivers an ambient-mode call as if it came from MainActivity.
Future<void> simulateAmbientCall(String method, [Object? arguments]) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'ambient_mode',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        null,
      );
}
