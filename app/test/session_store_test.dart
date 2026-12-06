import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:vera/globals.dart' as globals;
import 'package:vera/services/auth_service.dart';
import 'package:vera/services/session_store.dart';

/// What the secure storage mock holds; the mock reads and writes this map.
late Map<String, String> _secure;

/// Firebase Auth and Firestore for a sign-in as Sam, with one watched lesson.
MockClient _backend() => MockClient((request) async {
  if (request.url.host == 'identitytoolkit.googleapis.com') {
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
  if (request.url.host == 'firestore.googleapis.com') {
    return http.Response(
      json.encode({
        'fields': {
          'name': {'stringValue': 'Sam'},
          'pastVideos': {
            'arrayValue': {
              'values': [
                {'stringValue': 'Kinematics, Unit 1'},
              ],
            },
          },
        },
      }),
      200,
    );
  }
  return http.Response('unexpected request', 500);
});

Future<bool> _signIn({bool sharedComputer = false}) => http.runWithClient(
  () => AuthService().signInWithEmail(
    'sam@example.com',
    'pw',
    sharedComputer: sharedComputer,
  ),
  _backend,
);

/// What Vera does on the next launch: the in-memory state is gone.
void _restartApp() {
  SessionStore.instance.resetForTest();
  globals.isLoggedIn = false;
  globals.userId = '';
  globals.idToken = '';
  globals.userName = '';
}

Future<void> _expectNothingOnDisk() async {
  final prefs = await SharedPreferences.getInstance();
  for (final key in SessionStore.accountKeys) {
    expect(prefs.containsKey(key), isFalse, reason: '$key is on disk');
  }
  expect(_secure, isEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _secure = {};
    FlutterSecureStorage.setMockInitialValues(_secure);
    SharedPreferences.setMockInitialValues({'isLightTheme': true});
    _restartApp();
    globals.pastVideos = List<String>.filled(5, '', growable: true);
  });

  group('signing in', () {
    test('keeps the tokens out of SharedPreferences', () async {
      expect(await _signIn(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('auth_token'), isFalse);
      expect(prefs.containsKey('refresh_token'), isFalse);
      expect(_secure, {'auth_token': 'id-1', 'refresh_token': 'refresh-1'});
      expect(prefs.getString('userId'), 'uid-1');
      expect(await SessionStore.instance.isShared, isFalse);
    });

    test('stays signed in after a restart', () async {
      await _signIn();
      _restartApp();

      expect(await AuthService().isLoggedIn(), isTrue);
      expect(await AuthService().getSavedUserId(), 'uid-1');
      expect(await AuthService().validIdToken(), 'id-1');
    });

    test('drops data an earlier account left behind', () async {
      SharedPreferences.setMockInitialValues({
        'user_name': 'Previous student',
        'past_videos': ['Fluids, Unit 2', '', '', '', ''],
        'past_videos_list': ['Fluids, Unit 2', '', '', '', ''],
        'isLightTheme': true,
      });

      await _signIn();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('user_name'), 'Sam');
      expect(prefs.getStringList('past_videos'), [
        'Kinematics, Unit 1',
        '',
        '',
        '',
        '',
      ]);
      expect(prefs.containsKey('past_videos_list'), isFalse);
      expect(prefs.getBool('isLightTheme'), isTrue);
    });
  });

  group('upgrading from plain-text tokens', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'auth_token': 'id-1',
        'refresh_token': 'refresh-1',
        'user_email': 'sam@example.com',
        'expiry_time': DateTime.now()
            .add(const Duration(hours: 1))
            .toIso8601String(),
        'userId': 'uid-1',
      });
    });

    test('moves them into secure storage and keeps the student signed in',
        () async {
      expect(await AuthService().isLoggedIn(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('auth_token'), isFalse);
      expect(prefs.containsKey('refresh_token'), isFalse);
      expect(_secure, {'auth_token': 'id-1', 'refresh_token': 'refresh-1'});
      expect(await AuthService().validIdToken(), 'id-1');
    });

    test('keeps a newer token already in secure storage', () async {
      _secure['refresh_token'] = 'refresh-2';

      expect(await AuthService().isLoggedIn(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('refresh_token'), isFalse);
      expect(_secure['refresh_token'], 'refresh-2');
      expect(_secure['auth_token'], 'id-1');
    });
  });

  group('on a shared computer', () {
    test('writes nothing about the account to disk', () async {
      expect(await _signIn(sharedComputer: true), isTrue);

      await _expectNothingOnDisk();
      expect(await SessionStore.instance.isShared, isTrue);
      expect(await AuthService().isLoggedIn(), isTrue);
      expect(await AuthService().validIdToken(), 'id-1');
      expect(await AuthService().getSavedUserName(), 'Sam');
      expect(await getPastVideosLocally(), [
        'Kinematics, Unit 1',
        '',
        '',
        '',
        '',
      ]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('isLightTheme'), isTrue);
    });

    test('ends the session when the app closes', () async {
      await _signIn(sharedComputer: true);
      _restartApp();

      expect(await AuthService().isLoggedIn(), isFalse);
      expect(await AuthService().getSavedUserName(), isNull);
      expect(await getPastVideosLocally(), List<String>.filled(5, ''));
    });

    test('signing out clears it and the next sign-in is saved again',
        () async {
      await _signIn(sharedComputer: true);
      await AuthService().signOut();

      expect(await AuthService().isLoggedIn(), isFalse);
      expect(await SessionStore.instance.isShared, isFalse);
      await _expectNothingOnDisk();

      await _signIn();
      expect(_secure, {'auth_token': 'id-1', 'refresh_token': 'refresh-1'});
    });
  });

  group('when secure storage fails', () {
    test('keeps the tokens in memory, never in plain text', () async {
      // An unmodifiable map makes every write to the mock throw.
      _secure = Map<String, String>.unmodifiable({});
      FlutterSecureStorage.setMockInitialValues(_secure);

      expect(await _signIn(), isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('auth_token'), isFalse);
      expect(prefs.containsKey('refresh_token'), isFalse);
      expect(await AuthService().isLoggedIn(), isTrue);
      expect(await AuthService().validIdToken(), 'id-1');

      _restartApp();
      expect(await AuthService().isLoggedIn(), isFalse);
    });
  });
}
