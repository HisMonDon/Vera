import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:vera/globals.dart' as globals;
import 'package:vera/services/auth_service.dart';
import 'package:vera/services/session_store.dart';

/// Stands in for Firebase Auth and Firestore so no request leaves the test.
class _FakeBackend {
  /// The `pastVideos` field on the user's document; null leaves it out.
  List<String>? serverHistory;
  int getStatus = 200;
  int patchStatus = 200;

  /// Runs while a PATCH is "in flight", before its response arrives.
  void Function()? duringPatch;

  final List<http.Request> requests = [];

  List<http.Request> get patches =>
      requests.where((r) => r.method == 'PATCH').toList();

  List<String> patchedHistory(http.Request request) {
    final body = json.decode(request.body) as Map<String, dynamic>;
    final values = body['fields']['pastVideos']['arrayValue']['values'] as List;
    return values.map((v) => v['stringValue'] as String).toList();
  }

  MockClient get client => MockClient((request) async {
    requests.add(request);
    final host = request.url.host;

    if (host == 'identitytoolkit.googleapis.com') {
      return http.Response(
        json.encode({
          'idToken': 'id-1',
          'refreshToken': 'refresh-1',
          'expiresIn': '3600',
          'localId': 'uid-1',
        }),
        200,
      );
    }

    if (host == 'firestore.googleapis.com' && request.method == 'GET') {
      if (getStatus != 200) {
        return http.Response('{"error":{"code":$getStatus}}', getStatus);
      }
      final fields = <String, dynamic>{
        'name': {'stringValue': 'Sam'},
        if (serverHistory != null)
          'pastVideos': {
            'arrayValue': {
              'values': [
                for (final v in serverHistory!) {'stringValue': v},
              ],
            },
          },
      };
      return http.Response(json.encode({'fields': fields}), 200);
    }

    if (host == 'firestore.googleapis.com' && request.method == 'PATCH') {
      duringPatch?.call();
      if (patchStatus == 200) serverHistory = patchedHistory(request);
      return http.Response('{}', patchStatus);
    }

    return http.Response('unexpected request', 500);
  });

  Future<T> run<T>(Future<T> Function() body) =>
      http.runWithClient(body, () => client);
}

List<String> _blank() => List<String>.filled(5, '', growable: true);

/// A signed-in session whose ID token is still fresh, so no refresh happens.
void _signedInPrefs({List<String>? cachedHistory}) {
  FlutterSecureStorage.setMockInitialValues({
    'auth_token': 'id-1',
    'refresh_token': 'refresh-1',
  });
  SharedPreferences.setMockInitialValues({
    'user_email': 'sam@example.com',
    'expiry_time': DateTime.now()
        .add(const Duration(hours: 1))
        .toIso8601String(),
    'userId': 'uid-1',
    if (cachedHistory != null) 'past_videos': cachedHistory,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeBackend backend;

  setUp(() {
    backend = _FakeBackend();
    FlutterSecureStorage.setMockInitialValues({});
    SessionStore.instance.resetForTest();
    globals.isLoggedIn = false;
    globals.userId = '';
    globals.idToken = '';
    globals.userName = '';
    globals.pastVideos = _blank();
  });

  group('mergePastVideos', () {
    test('puts the newest first and drops blanks and repeats', () {
      expect(mergePastVideos('B', ['A', '', 'B', 'C', 'A']), [
        'B',
        'A',
        'C',
        '',
        '',
      ]);
    });

    test('keeps at most five lessons', () {
      expect(mergePastVideos('X', ['A', 'B', 'C', 'D', 'E', 'F']), [
        'X',
        'A',
        'B',
        'C',
        'D',
      ]);
    });

    test('pads an empty history to five rows', () {
      expect(mergePastVideos(null, const []), _blank());
    });
  });

  group('recordPastVideoInFirestore', () {
    test('adds to the server history when this device has none', () async {
      // The original bug: a fresh sign-in has a blank local list, and the
      // first lesson watched replaced the account's history with it.
      _signedInPrefs();
      globals.userId = 'uid-1';
      backend.serverHistory = ['A', 'B', 'C', 'D', 'E'];

      final saved = await backend.run(
        () => recordPastVideoInFirestore('uid-1', 'X'),
      );

      expect(saved, isTrue);
      expect(backend.patches, hasLength(1));
      final patch = backend.patches.single;
      expect(patch.url.queryParameters['updateMask.fieldPaths'], 'pastVideos');
      expect(patch.headers['Authorization'], 'Bearer id-1');
      expect(backend.patchedHistory(patch), ['X', 'A', 'B', 'C', 'D']);
      expect(globals.pastVideos, ['X', 'A', 'B', 'C', 'D']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('past_videos'), ['X', 'A', 'B', 'C', 'D']);
    });

    test('moves a rewatched lesson to the top without repeating it', () async {
      _signedInPrefs();
      globals.userId = 'uid-1';
      backend.serverHistory = ['A', 'B', 'C'];

      await backend.run(() => recordPastVideoInFirestore('uid-1', 'C'));

      expect(backend.patchedHistory(backend.patches.single), [
        'C',
        'A',
        'B',
        '',
        '',
      ]);
    });

    test('keeps lessons from this device that never reached the server',
        () async {
      _signedInPrefs();
      globals.userId = 'uid-1';
      globals.pastVideos = ['X', 'L', '', '', ''];
      backend.serverHistory = ['A', 'B'];

      await backend.run(() => recordPastVideoInFirestore('uid-1', 'X'));

      expect(backend.patchedHistory(backend.patches.single), [
        'X',
        'A',
        'B',
        'L',
        '',
      ]);
    });

    test('writes nothing when the server history cannot be read', () async {
      _signedInPrefs(cachedHistory: ['A', 'B', '', '', '']);
      globals.userId = 'uid-1';
      globals.pastVideos = ['X', 'A', 'B', '', ''];
      backend.serverHistory = ['A', 'B', 'C', 'D', 'E'];
      backend.getStatus = 503;

      final saved = await backend.run(
        () => recordPastVideoInFirestore('uid-1', 'X'),
      );

      expect(saved, isFalse);
      expect(backend.patches, isEmpty);
      expect(backend.serverHistory, ['A', 'B', 'C', 'D', 'E']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('past_videos'), ['A', 'B', '', '', '']);
    });

    test('treats a missing profile document as an empty history', () async {
      _signedInPrefs();
      globals.userId = 'uid-1';
      backend.getStatus = 404;

      final saved = await backend.run(
        () => recordPastVideoInFirestore('uid-1', 'X'),
      );

      expect(saved, isTrue);
      expect(backend.patchedHistory(backend.patches.single), [
        'X',
        '',
        '',
        '',
        '',
      ]);
    });

    test('reports failure when the write is rejected', () async {
      _signedInPrefs();
      globals.userId = 'uid-1';
      globals.pastVideos = ['X', '', '', '', ''];
      backend.serverHistory = ['A'];
      backend.patchStatus = 403;

      final saved = await backend.run(
        () => recordPastVideoInFirestore('uid-1', 'X'),
      );

      expect(saved, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('past_videos'), isNull);
    });

    test('does not show the history to whoever signed in meanwhile',
        () async {
      _signedInPrefs();
      globals.userId = 'uid-1';
      backend.serverHistory = ['A', 'B'];
      backend.duringPatch = () {
        globals.userId = '';
        globals.pastVideos = _blank();
      };

      final saved = await backend.run(
        () => recordPastVideoInFirestore('uid-1', 'X'),
      );

      expect(saved, isTrue);
      expect(globals.pastVideos, _blank());
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('past_videos'), isNull);
    });
  });

  group('signInWithEmail', () {
    test('loads the account history and drops lessons from before sign-in',
        () async {
      SharedPreferences.setMockInitialValues({});
      globals.pastVideos = ['Watched signed out', '', '', '', ''];
      backend.serverHistory = ['A', 'B', 'C'];

      final ok = await backend.run(
        () => AuthService().signInWithEmail('sam@example.com', 'pw'),
      );

      expect(ok, isTrue);
      expect(globals.pastVideos, ['A', 'B', 'C', '', '']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('past_videos'), ['A', 'B', 'C', '', '']);
    });

    test('starts blank when the history cannot be read', () async {
      SharedPreferences.setMockInitialValues({});
      globals.pastVideos = ['Watched signed out', '', '', '', ''];
      backend.serverHistory = ['A', 'B', 'C'];
      backend.getStatus = 503;

      final ok = await backend.run(
        () => AuthService().signInWithEmail('sam@example.com', 'pw'),
      );

      expect(ok, isTrue);
      expect(globals.pastVideos, _blank());
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('past_videos'), isNull);
    });

    test('then watching a lesson keeps the rest of the history', () async {
      SharedPreferences.setMockInitialValues({});
      backend.serverHistory = ['A', 'B', 'C', 'D', 'E'];

      await backend.run(() async {
        await AuthService().signInWithEmail('sam@example.com', 'pw');
        globals.pastVideos = mergePastVideos('X', globals.pastVideos);
        await recordPastVideoInFirestore(globals.userId, 'X');
      });

      expect(backend.serverHistory, ['X', 'A', 'B', 'C', 'D']);
    });
  });
}
