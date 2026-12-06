import 'dart:async';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vera/globals.dart' as globals;

class AuthService {
  final String apiKey = const String.fromEnvironment('FIREBASE_API_KEY');
  final String _signInUrl =
      'https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword';
  final String _signUpUrl =
      'https://identitytoolkit.googleapis.com/v1/accounts:signUp';
  final String _tokenRefreshUrl = 'https://securetoken.googleapis.com/v1/token';

  static const String _tokenKey = 'auth_token';
  static const String _refreshTokenKey = 'refresh_token';
  static const String _userEmailKey = 'user_email';
  static const String _expiryTimeKey = 'expiry_time';

  /// Refresh errors that mean the session is over and the student has to
  /// sign in again. Anything else (rate limits, an invalid or restricted API
  /// key, server errors, no network) can pass, so the session is kept.
  static const Set<String> _sessionEndedErrors = {
    'TOKEN_EXPIRED',
    'USER_DISABLED',
    'USER_NOT_FOUND',
    'INVALID_REFRESH_TOKEN',
    'MISSING_REFRESH_TOKEN',
  };

  /// The error code in a Google API error body, e.g. 'TOKEN_EXPIRED', or ''
  /// when the body has none.
  static String _errorCode(String body) {
    try {
      final message = json.decode(body)['error']?['message'];
      if (message is String) return message.split(' : ').first.trim();
    } catch (_) {
      // Not JSON, or not shaped like an error: no code.
    }
    return '';
  }

  Future<void> saveUserName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_name', name);
  }

  Future<String?> getSavedUserName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('user_name');
  }

  //var pastVideos = List<String>.filled(5, '');
  Future<List<String>?> getPastVideos() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList('past_videos_list');
  }

  Future<void> savePastVideos(List<String> videos) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('past_videos_list', videos);
  }

  static String _describeAuthError(String? code) {
    final key = (code ?? '').split(' : ').first.trim();
    switch (key) {
      case 'EMAIL_NOT_FOUND':
      case 'INVALID_PASSWORD':
      case 'INVALID_LOGIN_CREDENTIALS':
        return 'Incorrect email or password.';
      case 'INVALID_EMAIL':
        return 'That email address is not valid.';
      case 'USER_DISABLED':
        return 'This account has been disabled.';
      case 'TOO_MANY_ATTEMPTS_TRY_LATER':
        return 'Too many attempts. Please wait a few minutes and try again.';
      case 'EMAIL_EXISTS':
        return 'An account with this email already exists.';
      case 'WEAK_PASSWORD':
        return 'Password must be at least 6 characters.';
      case 'OPERATION_NOT_ALLOWED':
        return 'Email sign-in is currently unavailable.';
      case '':
        return 'Something went wrong. Please try again.';
      default:
        return key;
    }
  }

  static String _describeException(Object error) {
    if (error is TimeoutException) {
      return 'The request timed out. Please check your connection.';
    }
    return 'Could not reach the server. Please check your connection.';
  }

  Future<bool> signInWithEmail(String email, String password) async {
    globals.errorMessage = '';
    try {
      final response = await http
          .post(
            Uri.parse('$_signInUrl?key=$apiKey'),
            headers: {'Content-Type': 'application/json'},
            body: json.encode({
              'email': email,
              'password': password,
              'returnSecureToken': true,
            }),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        final error = json.decode(response.body);
        final code = error['error']?['message'] as String?;
        print("Login error: $code");
        globals.errorMessage = _describeAuthError(code);
        return false;
      }

      final data = json.decode(response.body);
      await _saveAuthData(data, email);

      try {
        final name = await getUserNameFromFirestore(
          data['localId'],
          data['idToken'],
        );
        if (name != null) {
          globals.userName = name;
          await saveUserName(name);
        }
      } catch (firestoreError) {
        print("Firestore error: $firestoreError");
      }

      // Start from the account's own history. Keeping whatever was in memory
      // (lessons watched while signed out, possibly by someone else) and
      // saving it on the next lesson used to replace the server list.
      final history = await fetchPastVideosFromFirestore(
        data['localId'],
        data['idToken'],
      );
      globals.pastVideos = mergePastVideos(null, history ?? const []);
      if (history != null) {
        await savePastVideosLocally(globals.pastVideos);
      }

      globals.isLoggedIn = true;
      globals.userId = data['localId'];
      globals.idToken = data['idToken'];

      return true;
    } catch (e) {
      print("Login exception: $e");
      globals.errorMessage = _describeException(e);
      return false;
    }
  }

  Future<bool> verifyCurrentPassword(String email, String password) async {
    try {
      final response = await http.post(
        Uri.parse('$_signInUrl?key=$apiKey'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'email': email,
          'password': password,
          'returnSecureToken': false,
        }),
      );

      return response.statusCode == 200;
    } catch (e) {
      print("Password verification error: $e");
      return false;
    }
  }

  Future<bool> changePassword(
    String currentPassword,
    String newPassword,
  ) async {
    try {
      final email = await getCurrentUserEmail();
      if (email == null || email.isEmpty) {
        globals.errorMessage = 'User session error. Please log in again.';
        return false;
      }
      final signInResponse = await http.post(
        Uri.parse('$_signInUrl?key=$apiKey'),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'email': email,
          'password': currentPassword,
          'returnSecureToken': true,
        }),
      );

      if (signInResponse.statusCode != 200) {
        globals.errorMessage =
            'Authentication failed. Please check your current password.';
        return false;
      }
      final authData = json.decode(signInResponse.body);
      final freshToken = authData['idToken'];
      final url =
          'https://identitytoolkit.googleapis.com/v1/accounts:update?key=$apiKey';
      final response = await http.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: json.encode({
          'idToken': freshToken,
          'password': newPassword,
          'returnSecureToken': true,
        }),
      );

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        await _saveAuthData(data, email);
        globals.idToken = data['idToken'];
        return true;
      } else {
        final error = json.decode(response.body);
        globals.errorMessage = error['error']['message'];
        return false;
      }
    } catch (e) {
      print("Password change error: $e");
      globals.errorMessage = e.toString();
      return false;
    }
  }

  Future<bool> registerWithEmail(
    String email,
    String password,
    String name,
  ) async {
    globals.errorMessage = '';
    try {
      final response = await http
          .post(
            Uri.parse('$_signUpUrl?key=$apiKey'),
            headers: {'Content-Type': 'application/json'},
            body: json.encode({
              'email': email,
              'password': password,
              'returnSecureToken': true,
            }),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        final error = json.decode(response.body);
        final code = error['error']?['message'] as String?;
        print("Registration error: $code");
        globals.errorMessage = _describeAuthError(code);
        return false;
      }

      final data = json.decode(response.body);
      await _saveAuthData(data, email);
      globals.isLoggedIn = true;
      globals.userId = data['localId'];
      globals.idToken = data['idToken'];
      globals.userName = name;
      await saveUserName(name);

      try {
        await saveUserNameToFirestore(data['localId'], name, data['idToken']);
        await saveThemePreferenceToFirestore(
          data['localId'],
          globals.isLight,
          data['idToken'],
        );
      } catch (firestoreError) {
        print("Firestore error during registration: $firestoreError");
      }
      return true;
    } catch (e) {
      print("Registration exception: $e");
      globals.errorMessage = _describeException(e);
      return false;
    }
  }

  Future<void> _saveAuthData(Map<String, dynamic> data, String email) async {
    final prefs = await SharedPreferences.getInstance();
    final token = data['idToken'];
    final refreshToken = data['refreshToken'];
    final expiresIn = int.parse(data['expiresIn']);
    final expiryTime = DateTime.now()
        .add(Duration(seconds: expiresIn))
        .toIso8601String();
    final localId = data['localId'];

    await prefs.setString(_tokenKey, token);
    await prefs.setString(_refreshTokenKey, refreshToken);
    await prefs.setString(_userEmailKey, email);
    await prefs.setString(_expiryTimeKey, expiryTime);
    await prefs.setString('userId', localId);
    globals.userId = localId;
    globals.idToken = token;
  }

  Future<bool> refreshToken() async {
    final prefs = await SharedPreferences.getInstance();
    final refreshToken = prefs.getString(_refreshTokenKey);

    if (refreshToken == null) return false;

    final expiryTimeString = prefs.getString(_expiryTimeKey);
    if (expiryTimeString != null) {
      final expiryTime = DateTime.tryParse(expiryTimeString);
      if (expiryTime != null &&
          expiryTime.isAfter(DateTime.now().add(const Duration(minutes: 5)))) {
        return true;
      }
    }

    try {
      final response = await http
          .post(
            Uri.parse('$_tokenRefreshUrl?key=$apiKey'),
            headers: {'Content-Type': 'application/json'},
            body: json.encode({
              'grant_type': 'refresh_token',
              'refresh_token': refreshToken,
            }),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final email = prefs.getString(_userEmailKey) ?? '';
        final mappedData = {
          'idToken': data['id_token'],
          'refreshToken': data['refresh_token'],
          'expiresIn': data['expires_in'],
          'localId': data['user_id'],
        };
        await _saveAuthData(mappedData, email);
        print("Token refreshed successfully.");
        return true;
      }

      final code = _errorCode(response.body);
      print("Failed to refresh token: ${response.statusCode} $code");
      // Signing out on any 4xx logged everyone out during a rate limit or an
      // API key problem, and it left the name and history behind for the
      // next person on the computer.
      if (_sessionEndedErrors.contains(code)) {
        await _clearSession(prefs);
      }
      return false;
    } catch (e) {
      print("Token refresh error: $e");
      return false;
    }
  }

  Future<String> validIdToken() async {
    await refreshToken();
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_tokenKey) ?? '';
    globals.idToken = token;
    return token;
  }

  /// Ends the session on this device: the credentials, the account's cached
  /// name and history, and their in-memory copies, so the next person on a
  /// shared computer sees none of it. Theme and pet settings belong to the
  /// device and stay.
  Future<void> _clearSession(SharedPreferences prefs) async {
    await prefs.remove(_tokenKey);
    await prefs.remove(_refreshTokenKey);
    await prefs.remove(_userEmailKey);
    await prefs.remove(_expiryTimeKey);
    await prefs.remove('userId');
    await prefs.remove('user_name');
    await prefs.remove('past_videos');
    await prefs.remove('past_videos_list');

    // The video player saves history whenever userId and idToken are set, so
    // leaving them in memory kept writing to the signed-out account.
    globals.isLoggedIn = false;
    globals.userId = '';
    globals.idToken = '';
    globals.userName = '';
    globals.pastVideos = List<String>.filled(maxPastVideos, '', growable: true);
  }

  Future<bool> isLoggedIn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_tokenKey);
      if (token == null) return false;

      if (prefs.getString(_refreshTokenKey) != null) return true;

      final expiryTimeString = prefs.getString(_expiryTimeKey);
      if (expiryTimeString == null) return false;
      return DateTime.parse(expiryTimeString).isAfter(DateTime.now());
    } catch (e) {
      return false;
    }
  }

  Future<String?> getCurrentUserEmail() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_userEmailKey);
    } catch (e) {
      return null;
    }
  }

  Future<void> signOut() async {
    final prefs = await SharedPreferences.getInstance();
    await _clearSession(prefs);
  }

  Future<void> saveUserNameToFirestore(
    String uid,
    String name,
    String idToken,
  ) async {
    if (uid.isEmpty || idToken.isEmpty) return;
    // updateMask limits the PATCH to this field; without it Firestore
    // replaces the whole document and erases the theme and past videos.
    final url =
        'https://firestore.googleapis.com/v1/projects/vera-a4111/databases/(default)/documents/users/$uid?updateMask.fieldPaths=name';

    final response = await http.patch(
      Uri.parse(url),
      headers: {
        'Authorization': 'Bearer $idToken',
        'Content-Type': 'application/json',
      },
      body: json.encode({
        'fields': {
          'name': {'stringValue': name},
        },
      }),
    );

    if (response.statusCode == 200) {
      globals.userName = name;
      await saveUserName(name);
    }
  }

  Future<String?> getUserNameFromFirestore(String uid, String idToken) async {
    final url =
        'https://firestore.googleapis.com/v1/projects/vera-a4111/databases/(default)/documents/users/$uid';
    final response = await http.get(
      Uri.parse(url),
      headers: {'Authorization': 'Bearer $idToken'},
    );

    if (response.statusCode == 200) {
      final data = json.decode(response.body);
      if (data['fields'] != null &&
          data['fields']['name'] != null &&
          data['fields']['name']['stringValue'] != null) {
        return data['fields']['name']['stringValue'];
      }
    }
    return null;
  }

  Future<void> saveThemePreferenceToFirestore(
    String uid,
    bool isLight,
    String idToken,
  ) async {
    if (uid.isEmpty || idToken.isEmpty) return;
    final url =
        'https://firestore.googleapis.com/v1/projects/vera-a4111/databases/(default)/documents/users/$uid?updateMask.fieldPaths=isLightTheme';

    await http.patch(
      Uri.parse(url),
      headers: {
        'Authorization': 'Bearer $idToken',
        'Content-Type': 'application/json',
      },
      body: json.encode({
        'fields': {
          'isLightTheme': {'booleanValue': isLight},
        },
      }),
    );
  }

  Future<bool?> getThemePreferenceFromFirestore(
    String uid,
    String idToken,
  ) async {
    final url =
        'https://firestore.googleapis.com/v1/projects/vera-a4111/databases/(default)/documents/users/$uid';
    try {
      final response = await http.get(
        Uri.parse(url),
        headers: {'Authorization': 'Bearer $idToken'},
      );

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        if (data['fields']?['isLightTheme']?['booleanValue'] != null) {
          return data['fields']['isLightTheme']['booleanValue'];
        }
      }
    } catch (e) {
      print("Error getting theme from Firestore: $e");
    }
    return null;
  }
}

Future<void> savePastVideos(List<String> videos) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setStringList('past_videos_list', videos);
}

/// How many recently watched lessons are kept. Matches the `pastVideos` size
/// limit in firestore.rules.
const int maxPastVideos = 5;

/// Newest-first watch history: [newest] (when given), then [existing] in
/// order, skipping blanks and repeats, capped at [maxPastVideos] and padded
/// with '' so the Home list always has the same number of rows.
List<String> mergePastVideos(String? newest, Iterable<String> existing) {
  final merged = <String>[];
  for (final video in [if (newest != null) newest, ...existing]) {
    if (video.isEmpty || merged.contains(video)) continue;
    merged.add(video);
    if (merged.length == maxPastVideos) break;
  }
  while (merged.length < maxPastVideos) {
    merged.add('');
  }
  return merged;
}

/// The watch history stored on the account, or null when it could not be
/// read. A missing document or field is an empty history, not a failure.
///
/// Callers must not write history after a null: without the server copy, the
/// write would replace lessons recorded on another device or before sign-in.
Future<List<String>?> fetchPastVideosFromFirestore(
  String uid,
  String idToken,
) async {
  if (uid.isEmpty || idToken.isEmpty) return null;
  final url =
      'https://firestore.googleapis.com/v1/projects/vera-a4111/databases/(default)/documents/users/$uid';
  try {
    final response = await http.get(
      Uri.parse(url),
      headers: {'Authorization': 'Bearer $idToken'},
    ).timeout(const Duration(seconds: 15));

    // No profile document yet, e.g. a new account whose first write failed.
    if (response.statusCode == 404) return <String>[];
    if (response.statusCode != 200) return null;

    final data = json.decode(response.body);
    final values = data['fields']?['pastVideos']?['arrayValue']?['values'];
    if (values is! List) return <String>[];
    return values
        .map((item) => item is Map ? item['stringValue'] : null)
        .whereType<String>()
        .toList();
  } catch (e) {
    print("Error fetching past videos from Firestore: $e");
    return null;
  }
}

/// Puts [entry] at the top of the account's watch history.
///
/// Reads the server copy first and merges into it, so neither a fresh sign-in
/// (when the local list is empty) nor a second device can replace the history
/// with a shorter list. Writes nothing and returns false when the server copy
/// cannot be read.
Future<bool> recordPastVideoInFirestore(String uid, String entry) async {
  if (uid.isEmpty || entry.isEmpty) return false;

  final freshToken = await AuthService().validIdToken();
  if (freshToken.isEmpty) return false;

  final serverVideos = await fetchPastVideosFromFirestore(uid, freshToken);
  if (serverVideos == null) return false;

  // Server order first, since it already holds lessons watched on other
  // devices. This device's entries that never reached the server (for
  // example, watched while offline) fill any rows left over, but only when
  // they belong to the same account.
  final pastVideos = mergePastVideos(entry, [
    ...serverVideos,
    if (globals.userId == uid) ...globals.pastVideos,
  ]);

  final url =
      'https://firestore.googleapis.com/v1/projects/vera-a4111/databases/(default)/documents/users/$uid?updateMask.fieldPaths=pastVideos';

  final videoValues = pastVideos
      .map((video) => {'stringValue': video})
      .toList();

  try {
    final response = await http
        .patch(
          Uri.parse(url),
          headers: {
            'Authorization': 'Bearer $freshToken',
            'Content-Type': 'application/json',
          },
          body: json.encode({
            'fields': {
              'pastVideos': {
                'arrayValue': {'values': videoValues},
              },
            },
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (response.statusCode != 200) {
      print(
        "Failed to save past videos to Firestore. Status: ${response.statusCode}, Body: ${response.body}",
      );
      return false;
    }
  } catch (e) {
    print("Error saving past videos to Firestore: $e");
    return false;
  }

  // Someone may have signed out (or in as someone else) while the request was
  // in flight; don't show this account's history to them.
  if (globals.userId == uid) {
    globals.pastVideos = pastVideos;
    await savePastVideosLocally(pastVideos);
  }
  return true;
}

Future<void> savePastVideosLocally(List<String> videos) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setStringList('past_videos', videos);
}

Future<List<String>> getPastVideosLocally() async {
  final prefs = await SharedPreferences.getInstance();
  final savedVideos = prefs.getStringList('past_videos');

  if (savedVideos == null || savedVideos.isEmpty) {
    return List<String>.filled(5, '');
  }
  var fullList = List<String>.from(savedVideos);
  while (fullList.length < 5) {
    fullList.add('');
  }
  return fullList.take(5).toList();
}
