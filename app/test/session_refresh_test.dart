import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:vera/globals.dart' as globals;
import 'package:vera/services/auth_service.dart';
import 'package:vera/services/session_store.dart';

const _history = ['Kinematics, Unit 1', '', '', '', ''];

/// What the secure storage mock holds; the mock reads and writes this map.
late Map<String, String> _secure;

/// A signed-in student whose ID token has expired, so the next call refreshes.
Map<String, Object> _expiredSession() => {
  'user_email': 'sam@example.com',
  'expiry_time': DateTime.now()
      .subtract(const Duration(minutes: 1))
      .toIso8601String(),
  'userId': 'uid-1',
  'user_name': 'Sam',
  'past_videos': _history,
  'past_videos_list': _history,
  'isLightTheme': true,
  'petEnabled': false,
};

void _signedInGlobals() {
  globals.isLoggedIn = true;
  globals.userId = 'uid-1';
  globals.idToken = 'old-id';
  globals.userName = 'Sam';
  globals.pastVideos = List<String>.of(_history);
}

http.Response _refreshError(int status, String message) => http.Response(
  json.encode({
    'error': {'code': status, 'message': message},
  }),
  status,
);

Future<T> _withRefreshResponse<T>(
  Future<http.Response> Function() respond,
  Future<T> Function() body,
) {
  return http.runWithClient(
    body,
    () => MockClient((request) {
      expect(request.url.host, 'securetoken.googleapis.com');
      return respond();
    }),
  );
}

Future<void> _expectSessionKept() async {
  final prefs = await SharedPreferences.getInstance();
  expect(_secure['refresh_token'], 'refresh-1');
  expect(_secure['auth_token'], 'old-id');
  expect(prefs.getString('userId'), 'uid-1');
  expect(prefs.getString('user_name'), 'Sam');
  expect(prefs.getStringList('past_videos'), _history);
  expect(globals.isLoggedIn, isTrue);
  expect(globals.userId, 'uid-1');
  expect(globals.userName, 'Sam');
  expect(globals.pastVideos, _history);
}

Future<void> _expectSessionCleared() async {
  final prefs = await SharedPreferences.getInstance();
  for (final key in [
    'auth_token',
    'refresh_token',
    'user_email',
    'expiry_time',
    'userId',
    'user_name',
    'past_videos',
    'past_videos_list',
  ]) {
    expect(prefs.containsKey(key), isFalse, reason: '$key should be removed');
  }
  expect(_secure, isEmpty);
  // Device settings, not account data.
  expect(prefs.getBool('isLightTheme'), isTrue);
  expect(prefs.getBool('petEnabled'), isFalse);

  expect(globals.isLoggedIn, isFalse);
  expect(globals.userId, isEmpty);
  expect(globals.idToken, isEmpty);
  expect(globals.userName, isEmpty);
  expect(globals.pastVideos, List<String>.filled(5, ''));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _secure = {'auth_token': 'old-id', 'refresh_token': 'refresh-1'};
    FlutterSecureStorage.setMockInitialValues(_secure);
    SharedPreferences.setMockInitialValues(_expiredSession());
    SessionStore.instance.resetForTest();
    _signedInGlobals();
  });

  group('refreshToken keeps the session when the failure can pass', () {
    final cases = <String, http.Response>{
      'rate limited (429)': _refreshError(429, 'TOO_MANY_ATTEMPTS_TRY_LATER'),
      'API key rejected (400)': _refreshError(
        400,
        'API key not valid. Please pass a valid API key.',
      ),
      'API key restricted (403)': _refreshError(
        403,
        'Requests from this referer are blocked.',
      ),
      'server error (503)': _refreshError(503, 'UNAVAILABLE'),
      'not JSON (502)': http.Response('<html>Bad Gateway</html>', 502),
    };

    cases.forEach((name, response) {
      test(name, () async {
        final ok = await _withRefreshResponse(
          () async => response,
          () => AuthService().refreshToken(),
        );

        expect(ok, isFalse);
        await _expectSessionKept();
        expect(await AuthService().isLoggedIn(), isTrue);
      });
    });

    test('no network', () async {
      final ok = await _withRefreshResponse(
        () async => throw http.ClientException('Failed host lookup'),
        () => AuthService().refreshToken(),
      );

      expect(ok, isFalse);
      await _expectSessionKept();
    });
  });

  group('refreshToken ends the session when Firebase says it is over', () {
    for (final code in [
      'TOKEN_EXPIRED',
      'USER_DISABLED',
      'USER_NOT_FOUND',
      'INVALID_REFRESH_TOKEN',
      'MISSING_REFRESH_TOKEN',
    ]) {
      test(code, () async {
        final ok = await _withRefreshResponse(
          () async => _refreshError(400, code),
          () => AuthService().refreshToken(),
        );

        expect(ok, isFalse);
        await _expectSessionCleared();
        expect(await AuthService().isLoggedIn(), isFalse);
      });
    }

    test('with detail after the code', () async {
      await _withRefreshResponse(
        () async => _refreshError(400, 'USER_DISABLED : disabled by admin'),
        () => AuthService().refreshToken(),
      );

      await _expectSessionCleared();
    });

    test('validIdToken then returns no token', () async {
      final token = await _withRefreshResponse(
        () async => _refreshError(400, 'INVALID_REFRESH_TOKEN'),
        () => AuthService().validIdToken(),
      );

      expect(token, isEmpty);
      await _expectSessionCleared();
    });
  });

  test('a successful refresh stores the new token', () async {
    final ok = await _withRefreshResponse(
      () async => http.Response(
        json.encode({
          'id_token': 'new-id',
          'refresh_token': 'refresh-2',
          'expires_in': '3600',
          'user_id': 'uid-1',
        }),
        200,
      ),
      () => AuthService().refreshToken(),
    );

    expect(ok, isTrue);
    expect(_secure['auth_token'], 'new-id');
    expect(_secure['refresh_token'], 'refresh-2');
    expect(globals.idToken, 'new-id');
    expect(globals.userName, 'Sam');
  });

  test('signOut clears the same data as an ended session', () async {
    await AuthService().signOut();

    await _expectSessionCleared();
  });
}
