import 'dart:async';
import 'dart:convert';
import 'dart:io' show NetworkInterface, InternetAddressType;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'selected_user_service.dart';
import 'socket_service.dart';

import 'package:flutter/foundation.dart' show kIsWeb, kReleaseMode, debugPrint;

class ApiService {
  // Automatically switch between localhost for Web/iOS and 10.0.2.2 for Android emulator
  // UPDATED: Uses laptop IP for local dev, and Production URL when deployed.
  /// Where the backend lives, settable at runtime.
  ///
  /// This was a compiled-in LAN address, and a compiled-in LAN address is wrong
  /// the first time the router hands out a different lease. It said
  /// 192.168.1.5 while the machine was on 192.168.1.14, so the phone was
  /// talking to nothing and EVERY screen looked broken rather than one.
  /// It has since moved again, to .16, then to 10.113.72.194 on eduroam, and
  /// then to 172.20.10.4 on a phone hotspot the same day -- which is the whole
  /// point: the built-in value is a starting guess, not an address to rely on.
  /// discoverServer() and the Settings override are what actually find it.
  ///
  /// The stored value wins, so correcting it is a few seconds in Settings
  /// instead of a rebuild. Nothing else in the app needs to know.
  ///
  /// Worth knowing when this looks like something else: Google sign-in fails
  /// this way too. The Google half happens on the device through Play
  /// Services and succeeds regardless, then the app posts the idToken HERE --
  /// so a stale address reads as "the Google account won't log in" rather
  /// than as a network problem.
  static String? _serverOverride;

  static String get baseUrl {
    final o = _serverOverride;
    if (o != null && o.isNotEmpty) return o;

    if (kReleaseMode) {
      // Production URL when deployed
      return const String.fromEnvironment('API_URL', defaultValue: 'https://your-production-server.com/api');
    }
    
    // For local development:
    // Web / iOS Simulator
    if (kIsWeb) return 'http://localhost:5000/api';

    // Physical Android device over Wi-Fi / LAN or USB
    const customUrl = String.fromEnvironment('API_URL');
    if (customUrl.isNotEmpty) return customUrl;
    
    return 'http://172.20.10.4:5000/api';
  }

  /// The address the user has set, or null when the built-in one is in use.
  static String? get serverOverride => _serverOverride;

  /// Point the app at a different machine. Pass null or '' to go back to the
  /// built-in address. Accepts a bare host or IP and fills in the rest, because
  /// "192.168.1.16" is what somebody reads off ipconfig, not a full URL.
  static Future<void> setServerOverride(String? value) async {
    var v = (value ?? '').trim();
    if (v.isNotEmpty) {
      if (!v.startsWith('http://') && !v.startsWith('https://')) v = 'http://$v';
      v = v.replaceAll(RegExp(r'/+$'), '');
      if (!RegExp(r':\d+').hasMatch(v.split('//').last)) v = '$v:5000';
      if (!v.endsWith('/api')) v = '$v/api';
    }
    final moved = _serverOverride != (v.isEmpty ? null : v);
    _serverOverride = v.isEmpty ? null : v;
    if (v.isEmpty) {
      await _prefs.remove('locus_server_url');
    } else {
      await _prefs.setString('locus_server_url', v);
    }
    // HTTP picks the new address up by itself, because every request reads
    // baseUrl again. The socket does not: it was built against the old one and
    // keeps trying it forever. Telling it here is what makes discovery -- which
    // runs in the background, after the home screen already opened a socket --
    // actually repair chats and calls rather than only the screens.
    if (moved) SocketService().rebindIfMoved();
  }

  /// Does this address actually answer? Used by the settings screen so somebody
  /// finds out immediately rather than from a screen that silently shows
  /// nothing, which is how this went unnoticed.
  static Future<bool> pingServer([String? url]) async {
    final target = url ?? baseUrl;
    try {
      final res = await http
          .get(Uri.parse('$target/auth/my-caregivers'), headers: _headers)
          .timeout(const Duration(seconds: 5));
      // 401 is a perfectly good answer here: something is listening and it is us.
      return res.statusCode == 200 || res.statusCode == 401;
    } catch (_) {
      return false;
    }
  }

  /// Find the machine running LOCUS on this wifi, without being told.
  ///
  /// A compiled-in LAN address has now been wrong three times in two days --
  /// .14, then .16, then .10 -- because the router hands out whatever lease it
  /// likes and nothing tells the phone. Every time, every screen in the app
  /// goes blank at once and it reads as "the app is broken" rather than "the
  /// address moved". Google sign-in fails this way too, which is what it looked
  /// like the first time.
  ///
  /// So the phone looks. It already knows its own address, and the server is on
  /// the same /24, so it probes every host on that subnet at once and keeps
  /// whichever answers. The probe is /auth/my-caregivers: a 401 is the ideal
  /// reply -- something is listening AND it is us, not a printer.
  ///
  /// Batched rather than 254 at once: a phone will happily try to open every
  /// socket you ask for and then fail most of them on a resource limit, which
  /// looks exactly like "nothing is there".
  static Future<String?> discoverServer({Duration perHost = const Duration(milliseconds: 900)}) async {
    if (kIsWeb) return null;
    final prefixes = <String>{};
    try {
      for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          final parts = addr.address.split('.');
          if (parts.length == 4) prefixes.add('${parts[0]}.${parts[1]}.${parts[2]}');
        }
      }
    } catch (_) {
      return null;
    }
    for (final prefix in prefixes) {
      for (var start = 1; start <= 254; start += 32) {
        final batch = <Future<String?>>[];
        for (var h = start; h < start + 32 && h <= 254; h++) {
          final url = 'http://$prefix.$h:5000/api';
          batch.add(() async {
            try {
              final res = await http
                  .get(Uri.parse('$url/auth/my-caregivers'))
                  .timeout(perHost);
              // 401 means our gateway answered and wanted a token.
              return (res.statusCode == 200 || res.statusCode == 401) ? url : null;
            } catch (_) {
              return null;
            }
          }());
        }
        for (final found in await Future.wait(batch)) {
          if (found != null) {
            debugPrint('[ApiService] found LOCUS at $found');
            return found;
          }
        }
      }
    }
    return null;
  }

  /// Make sure baseUrl points at something that answers, searching if not.
  ///
  /// Called once at startup. Anything already configured is tried first, so the
  /// common case costs one request and the scan only runs when the address has
  /// actually moved.
  static Future<bool> ensureServerReachable() async {
    if (kIsWeb || kReleaseMode) return true;
    if (await pingServer()) return true;
    debugPrint('[ApiService] $baseUrl did not answer; looking for the server');
    final found = await discoverServer();
    if (found == null) return false;
    await setServerOverride(found);
    return true;
  }

  static late SharedPreferences _prefs;
  static String? _token;
  static Map<String, dynamic>? _user;

  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    // Loaded before anything can call baseUrl, or the first requests go to
    // the built-in address and fail while the stored one sits unused.
    _serverOverride = _prefs.getString('locus_server_url');
    // Not awaited: the first screen should not wait on a subnet scan. It
    // corrects the address in the background and later requests pick it up.
    unawaited(ensureServerReachable());
    _token = _prefs.getString('locus_token');
    final userJson = _prefs.getString('locus_user');
    if (userJson != null) {
      final decoded = jsonDecode(userJson);
      // Unwrap nested 'user' key from legacy cached sessions
      if (decoded is Map && decoded['user'] is Map && decoded['_id'] == null) {
        _user = Map<String, dynamic>.from(decoded['user']);
        // Re-save in unwrapped format
        await _prefs.setString('locus_user', jsonEncode(_user));
      } else {
        _user = Map<String, dynamic>.from(decoded);
      }
    }
  }

  static bool get isLoggedIn => _token != null;
  static String? get token => _token;
  static Map<String, dynamic>? get user => _user;
  static String get userRole => _user?['role'] ?? _user?['user']?['role'] ?? 'user';

  /// Frame images are authorised now, and Flutter's Image.network DOES accept
  /// headers, so the phone sends the session token in the header and never puts
  /// a credential in a URL the way the web has to.
  static Map<String, String> get imageHeaders =>
      _token == null ? const {} : {'Authorization': 'Bearer $_token'};

  static Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (_token != null) 'Authorization': 'Bearer $_token',
  };

  static Future<Map<String, dynamic>> put(String endpoint, Map<String, dynamic> body) async {
    final res = await http.put(
      Uri.parse('$baseUrl$endpoint'),
      headers: _headers,
      body: jsonEncode(body),
    );
    if (res.body.isEmpty) return {'statusCode': res.statusCode};
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  // ── Privacy (Module A FE-4/FE-5, Module 10 FE-3) ────────────────────────

  /// What is switched on, plus whether the pipeline has gone dead by itself
  /// (the washroom rule, or a place the wearer named).
  static Future<Map<String, dynamic>> getPrivacy() async {
    final res = await http.get(Uri.parse('$baseUrl/users/me/privacy'), headers: _headers);
    if (res.statusCode != 200) return {};
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Every field is optional, so the one-tap toggle sends {'mode': ...} alone.
  static Future<bool> setPrivacy(Map<String, dynamic> patch) async {
    final res = await http.put(Uri.parse('$baseUrl/users/me/privacy'),
        headers: _headers, body: jsonEncode(patch));
    return res.statusCode == 200;
  }

  // ── Auth ────────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> register(String name, String email, String password, String role) async {
    final res = await http.post(
      Uri.parse('$baseUrl/auth/register'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name, 'email': email, 'password': password, 'role': role}),
    );
    final data = jsonDecode(res.body);
    if (res.statusCode == 201) {
      // After registration, log in to get a token
      final loginResult = await login(email, password);
      return loginResult;
    }
    return {'statusCode': res.statusCode, 'data': data};
  }

  static Future<Map<String, dynamic>> login(String email, String password) async {
    final res = await http.post(
      Uri.parse('$baseUrl/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password}),
    );
    final data = jsonDecode(res.body);
    if (res.statusCode == 200) {
      final token = data['access_token'] ?? data['token'];
      _token = token;
      // Fetch user profile from /me — response is { user: { _id, name, email, role, ... } }
      final meRes = await http.get(Uri.parse('$baseUrl/auth/me'), headers: _headers);
      Map<String, dynamic> user;
      if (meRes.statusCode == 200) {
        final body = jsonDecode(meRes.body);
        // Unwrap nested 'user' key if present
        user = body['user'] is Map ? Map<String, dynamic>.from(body['user']) : Map<String, dynamic>.from(body);
      } else {
        user = {'email': email};
      }
      await _saveSession(token, user);
    }
    return {'statusCode': res.statusCode, 'data': data};
  }

  static Future<void> _saveSession(String token, Map<String, dynamic> user) async {
    _token = token;
    _user = user;
    // A new session means a new identity. The live socket was built with the
    // previous token and the server pinned socket.user to it at connect, so
    // leaving it up gives one app two identities: HTTP as the new person,
    // socket as the old one. That is what refused a call for somebody who was
    // not making it. Dropped here, in the one place a session is established,
    // rather than depending on which screen is built first afterwards.
    SocketService().reset();
    SelectedUserService().clear();
    await _prefs.setString('locus_token', token);
    await _prefs.setString('locus_user', jsonEncode(user));
  }

  static Future<Map<String, dynamic>> googleLogin(String googleToken, {String role = 'caregiver', bool confirmRole = false}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/auth/google'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'token': googleToken, 'role': role, 'confirmRole': confirmRole}),
    ).timeout(const Duration(seconds: 10));
    final data = jsonDecode(res.body);
    if (res.statusCode == 200 && data['requiresRole'] != true) {
      final token = data['access_token'] ?? data['token'];
      _token = token;
      final meRes = await http.get(Uri.parse('$baseUrl/auth/me'), headers: _headers);
      Map<String, dynamic> user;
      if (meRes.statusCode == 200) {
        final body = jsonDecode(meRes.body);
        user = body['user'] is Map ? Map<String, dynamic>.from(body['user']) : Map<String, dynamic>.from(body);
      } else {
        user = data['user'] is Map ? Map<String, dynamic>.from(data['user']) : {};
      }
      await _saveSession(token, user);
    }
    return {'statusCode': res.statusCode, 'data': data};
  }

  static Future<Map<String, dynamic>> forgotPassword(String email) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/forgot-password'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'email': email}),
      );
      final data = jsonDecode(res.body);
      return {'statusCode': res.statusCode, 'data': data};
    } catch (e) {
      return {'statusCode': 500, 'data': {'error': e.toString()}};
    }
  }

  static Future<Map<String, dynamic>> resetPassword({required String id, required String token, required String newPassword}) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/auth/reset-password'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'id': id, 'token': token, 'newPassword': newPassword}),
      );
      final data = jsonDecode(res.body);
      return {'statusCode': res.statusCode, 'data': data};
    } catch (e) {
      return {'statusCode': 500, 'data': {'error': e.toString()}};
    }
  }

  static Future<void> logout() async {
    _token = null;
    _user = null;
    await _prefs.remove('locus_token');
    await _prefs.remove('locus_user');
    // Whoever this caregiver was looking at is not the next account's
    // business. See selected_user_service.dart.
    await SelectedUserService().clear();
    // And the live socket still carries the old token until it is rebuilt.
    SocketService().reset();
  }

  static Future<void> clearToken() async {
    _token = null;
    _user = null;
    await _prefs.remove('locus_token');
    await _prefs.remove('locus_user');
    // Whoever this caregiver was looking at is not the next account's
    // business. See selected_user_service.dart.
    await SelectedUserService().clear();
    // And the live socket still carries the old token until it is rebuilt.
    SocketService().reset();
  }

  static Future<void> updatePreferences(Map<String, dynamic> prefs) async {
    if (_token == null) throw Exception('Not authenticated');
    final res = await http.put(
      Uri.parse('$baseUrl/auth/preferences'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $_token'},
      body: jsonEncode(prefs),
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      _user?['notification_prefs'] = data['notification_prefs'];
      await _prefs.setString('locus_user', jsonEncode(_user));
    } else {
      throw Exception('Failed to update preferences');
    }
  }

  static Future<void> triggerEmergencySos({double? lat, double? lng}) async {
    if (_token == null) throw Exception('Not authenticated');
    
    final body = <String, dynamic>{};
    if (lat != null && lng != null) {
      body['lat'] = lat;
      body['lng'] = lng;
    }
    
    final res = await http.post(
      Uri.parse('$baseUrl/users/me/emergency'),
      headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $_token'},
      body: jsonEncode(body),
    );
    
    if (res.statusCode != 200) {
      throw Exception('Failed to trigger SOS: ${res.body}');
    }
  }

  // ── Medications (for own use or caregiver viewing) ──────────────────────

  static Future<List<dynamic>> getSchedule({String? userId}) async {
    final query = userId != null ? '?userId=$userId' : '';
    final res = await http.get(Uri.parse('$baseUrl/medications/schedule/today$query'), headers: _headers);
    if (res.statusCode == 200) {
      final list = (jsonDecode(res.body) is List ? jsonDecode(res.body) as List : []).toList();
      list.sort((a, b) {
        final tA = (a is Map && a['scheduled_time'] != null) ? a['scheduled_time'].toString() : '00:00';
        final tB = (b is Map && b['scheduled_time'] != null) ? b['scheduled_time'].toString() : '00:00';
        return tA.compareTo(tB);
      });
      return list;
    }
    return [];
  }

  static Future<Map<String, dynamic>> getAdherenceSummary({String? userId}) async {
    final query = userId != null ? '?user_id=$userId' : '';
    final res = await http.get(Uri.parse('$baseUrl/medications/adherence/summary$query'), headers: _headers);
    if (res.statusCode == 200) return jsonDecode(res.body);
    return {};
  }

  static Future<List<dynamic>> getMedications({String? userId}) async {
    final query = userId != null ? '?userId=$userId' : '';
    final res = await http.get(Uri.parse('$baseUrl/medications$query'), headers: _headers);
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      final list = (data is List ? data : (data['medications'] ?? [])).toList();
      for (var med in list) {
        if (med is Map && med['scheduled_times'] is List) {
          (med['scheduled_times'] as List).sort((a, b) => a.toString().compareTo(b.toString()));
        }
      }
      list.sort((a, b) {
        final timesA = (a is Map && a['scheduled_times'] is List) ? a['scheduled_times'] as List : [];
        final timesB = (b is Map && b['scheduled_times'] is List) ? b['scheduled_times'] as List : [];
        final tA = timesA.isNotEmpty ? timesA.first.toString() : '99:99';
        final tB = timesB.isNotEmpty ? timesB.first.toString() : '99:99';
        final comp = tA.compareTo(tB);
        if (comp != 0) return comp;
        return ((a is Map ? a['name'] : '') ?? '').toString().compareTo(((b is Map ? b['name'] : '') ?? '').toString());
      });
      return list;
    }
    return [];
  }

  static Future<List<dynamic>> getDoseHistory({String? userId, int limit = 20}) async {
    final query = userId != null ? '?userId=$userId&limit=$limit' : '?limit=$limit';
    final res = await http.get(Uri.parse('$baseUrl/medications/logs/history$query'), headers: _headers);
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : (data['history'] ?? []);
    }
    return [];
  }

  // ── Emergency (SOS) ────────────────────────────────────────────────────────
  
  static Future<void> triggerEmergency(double lat, double lng) async {
    final res = await http.post(
      Uri.parse('$baseUrl/users/me/emergency'),
      headers: _headers,
      body: jsonEncode({'lat': lat, 'lng': lng})
    );
    if (res.statusCode != 200) {
      throw Exception('Failed to trigger emergency: ${res.body}');
    }
  }
  
  static Future<void> cancelEmergency() async {
    final res = await http.delete(
      Uri.parse('$baseUrl/users/me/emergency'),
      headers: _headers,
    );
    if (res.statusCode != 200) {
      throw Exception('Failed to cancel emergency: ${res.body}');
    }
  }


  static Future<Map<String, dynamic>> recordDose(String medicationId, String status, String scheduledTime, {String? notes}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/medications/logs/'),
      headers: _headers,
      body: jsonEncode({
        'medication_id': medicationId, 
        'status': status, 
        'scheduled_time': scheduledTime,
        'verification_method': 'manual',
        if (notes != null) 'notes': notes
      }),
    );
    if (res.statusCode >= 400) {
      throw Exception(jsonDecode(res.body)['error'] ?? 'Failed to record dose');
    }
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> updateLog(String logId, String status, {String? notes}) async {
    final res = await http.patch(
      Uri.parse('$baseUrl/medications/logs/$logId'),
      headers: _headers,
      body: jsonEncode({
        'status': status,
        'verification_method': 'manual',
        if (notes != null) 'notes': notes
      }),
    );
    if (res.statusCode >= 400) {
      throw Exception(jsonDecode(res.body)['error'] ?? 'Failed to update log');
    }
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> snoozeLog(String logId, {int minutes = 10}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/medications/logs/$logId/snooze'),
      headers: _headers,
      body: jsonEncode({'snooze_duration_minutes': minutes}),
    );
    if (res.statusCode >= 400) {
      throw Exception(jsonDecode(res.body)['error'] ?? 'Failed to snooze log');
    }
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> createMedication({
    required String name,
    required String dosage,
    required List<String> scheduledTimes,
    String frequency = 'daily',
    String? instructions,
    List<int>? daysOfWeek,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/medications'),
      headers: _headers,
      body: jsonEncode({
        'name': name,
        'dosage': dosage,
        'scheduled_times': scheduledTimes,
        'frequency': frequency,
        'start_date': DateTime.now().toIso8601String(),
        if (instructions != null) 'instructions': instructions,
        if (daysOfWeek != null) 'days_of_week': daysOfWeek,
      }),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> updateMedication({
    required String id,
    required String name,
    required String dosage,
    required List<String> scheduledTimes,
    String frequency = 'daily',
    String? instructions,
    List<int>? daysOfWeek,
  }) async {
    final res = await http.put(
      Uri.parse('$baseUrl/medications/$id'),
      headers: _headers,
      body: jsonEncode({
        'name': name,
        'dosage': dosage,
        'scheduled_times': scheduledTimes,
        'frequency': frequency,
        if (instructions != null) 'instructions': instructions,
        if (daysOfWeek != null) 'days_of_week': daysOfWeek,
      }),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> deleteMedication(String id) async {
    final res = await http.delete(
      Uri.parse('$baseUrl/medications/$id'),
      headers: _headers,
    );
    return {'statusCode': res.statusCode};
  }



  // ── Link caregiver (elderly user only) ──────────────────────────────────

  static Future<Map<String, dynamic>> linkCaregiver(String caregiverEmail) async {
    final res = await http.post(
      Uri.parse('$baseUrl/auth/link-caregiver'),
      headers: _headers,
      body: jsonEncode({'caregiver_email': caregiverEmail}),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  // ── Caregiver endpoints ─────────────────────────────────────────────────

  static Future<List<dynamic>> getMonitoredUsers() async {
    final res = await http.get(Uri.parse('$baseUrl/caregiver/users'), headers: _headers);
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  static Future<Map<String, dynamic>> getUserSummary(String userId) async {
    final res = await http.get(Uri.parse('$baseUrl/caregiver/users/$userId/summary'), headers: _headers);
    if (res.statusCode == 200) return jsonDecode(res.body);
    return {};
  }


  // ── Caregiver actions ────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> sendMessage(String userId, String title, String message) async {
    final res = await http.post(
      Uri.parse('$baseUrl/caregiver/users/$userId/message'),
      headers: _headers,
      body: jsonEncode({'title': title, 'message': message}),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> statusCheck(String userId) async {
    final res = await http.post(
      Uri.parse('$baseUrl/caregiver/users/$userId/status-check'),
      headers: _headers,
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<List<dynamic>> getVerificationEvents(String userId, {int limit = 10}) async {
    final res = await http.get(
      Uri.parse('$baseUrl/caregiver/users/$userId/verification-events?limit=$limit'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  static Future<List<dynamic>> getAnomalies(String userId) async {
    final res = await http.get(
      Uri.parse('$baseUrl/caregiver/users/$userId/anomalies'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  // ── Notifications ───────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> getNotificationsData({int limit = 50, bool unreadOnly = false}) async {
    final params = 'limit=$limit${unreadOnly ? '&unread_only=true' : ''}';
    final res = await http.get(Uri.parse('$baseUrl/notifications?$params'), headers: _headers);
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is Map<String, dynamic> ? data : {'notifications': [], 'unread_count': 0};
    }
    return {'notifications': [], 'unread_count': 0};
  }

  static Future<List<dynamic>> getNotifications({int limit = 20, bool unreadOnly = false}) async {
    final data = await getNotificationsData(limit: limit, unreadOnly: unreadOnly);
    return data['notifications'] ?? [];
  }

  static Future<void> markNotificationRead(String id) async {
    await http.patch(Uri.parse('$baseUrl/notifications/$id/read'), headers: _headers);
  }

  static Future<void> markAllNotificationsRead() async {
    await http.patch(Uri.parse('$baseUrl/notifications/read-all'), headers: _headers);
  }

  static Future<void> acknowledgeNotification(String id) async {
    await http.patch(Uri.parse('$baseUrl/notifications/$id/acknowledge'), headers: _headers);
  }

  static Future<void> dismissNotification(String id) async {
    await http.delete(Uri.parse('$baseUrl/notifications/$id'), headers: _headers);
  }

  static Future<void> clearAllNotifications() async {
    await http.delete(Uri.parse('$baseUrl/notifications/clear-all'), headers: _headers);
  }

  static Future<void> respondNotification(String id, String message) async {
    await http.post(
      Uri.parse('$baseUrl/notifications/$id/respond'),
      headers: _headers,
      body: jsonEncode({'message': message}),
    );
  }

  static Future<void> snoozeNotification(String id, {int minutes = 10}) async {
    await http.post(
      Uri.parse('$baseUrl/notifications/$id/snooze'),
      headers: _headers,
      body: jsonEncode({'snooze_duration_minutes': minutes}),
    );
  }

  // ── AI Detection (proxied through Node.js backend) ─────────────────────

  static Future<Map<String, dynamic>> startDetection({
    String source = '',
    String medicationId = 'test',
    String scheduledTime = '08:00',
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/detection/start'),
      headers: _headers,
      body: jsonEncode({
        'source': source,
        'medication_id': medicationId,
        'scheduled_time': scheduledTime,
        'display': false,
      }),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> stopDetection() async {
    final res = await http.post(
      Uri.parse('$baseUrl/detection/stop'),
      headers: _headers,
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> getDetectionStatus() async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/detection/status'), headers: _headers);
      if (res.statusCode == 200) return jsonDecode(res.body);
    } catch (_) {}
    return {'is_running': false, 'buffer_size': 0};
  }

  static Future<List<dynamic>> getKeyframes({int limit = 50, String? userId}) async {
    final query = userId != null ? '&user_id=$userId' : '';
    final res = await http.get(
      Uri.parse('$baseUrl/detection/keyframes?limit=$limit$query'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  static Future<List<dynamic>> getMedicationFrames({int limit = 50, String? userId}) async {
    final query = userId != null ? '&user_id=$userId' : '';
    final res = await http.get(
      Uri.parse('$baseUrl/detection/medication_frames?limit=$limit$query'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  static String medicationFrameImageUrl(String frameId) => '$baseUrl/detection/medication_frames/$frameId/image';
  /// `width` asks the backend for a cached thumbnail instead of the full
  /// frame: 125 kB becomes 6.6 kB, which matters on a phone connection. It
  /// works for medication frames through this same route as well.
  static String keyframeImageUrl(String frameId, {int? width}) =>
      '$baseUrl/detection/keyframes/$frameId/image${width == null ? '' : '?w=$width'}';

  // ── Event Logs / Memory Search ──────────────────────────────────────────────

  /// Memories, optionally for one LOCAL day.
  ///
  /// With a date the server returns everything from that day; the old
  /// limit of 50 hid whole afternoons, which defeats the point of a memory
  /// aid. Without a date it returns the most recent, as before.
  static Future<List<dynamic>> getMemorySearchEvents({String? userId, String? date, int? limit}) async {
    final params = [
      if (date != null && date.isNotEmpty) 'date=$date',
      if (limit != null) 'limit=$limit',
      if (userId != null) 'userId=$userId',
    ].join('&');
    final res = await http.get(
      Uri.parse('$baseUrl/event-logs/memory-search${params.isEmpty ? '' : '?$params'}'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  /// Who watches this account, with names, for putting on a ringing screen.
  /// Returns an empty list rather than throwing when nobody is linked yet.
  static Future<List<dynamic>> getLinkedCaregivers() async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/auth/my-caregivers'), headers: _headers);
      if (res.statusCode != 200) return [];
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    } catch (e) {
      debugPrint('getLinkedCaregivers failed: $e');
      return [];
    }
  }

  /// A question in the wearer's own words: "where did I last put my keys?".
  /// Answered by the backend's memoryAgent, which understands the question with
  /// an LLM but finds the facts with a database query, so the answer cannot name
  /// a place the record does not hold. Returns null on any failure, which the
  /// caller treats as "keep filtering the rows on screen" rather than an error.
  static Future<Map<String, dynamic>?> askMemory(String question, {String? userId}) async {
    try {
      final res = await http.post(
        Uri.parse('$baseUrl/event-logs/ask${userId == null ? '' : '?userId=$userId'}'),
        headers: _headers,
        body: jsonEncode({'question': question}),
      );
      if (res.statusCode != 200 || res.body.isEmpty) return null;
      final data = jsonDecode(res.body);
      if (data is! Map || data['answer'] == null) return null;
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('askMemory failed: $e');
      return null;
    }
  }

  /// One day of the Core Module's output: timeline, anomalies, insights and
  /// the six summary figures. Same endpoint the web Activity Feed uses.
  static Future<Map<String, dynamic>?> getActivityTimeline({String? userId, String? date}) async {
    final params = [
      if (date != null && date.isNotEmpty) 'date=$date',
      if (userId != null) 'userId=$userId',
    ].join('&');
    final res = await http.get(
      Uri.parse('$baseUrl/event-logs/timeline${params.isEmpty ? '' : '?$params'}'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is Map<String, dynamic> ? data : null;
    }
    return null;
  }

  /// Where each belonging was last seen, in one call.
  ///
  /// GET /user-items/last-seen, the same endpoint the web dashboard's
  /// Belongings card reads. /user-items alone returns the enrolment list,
  /// which cannot answer "where is it now".
  static Future<List<dynamic>> getItemsLastSeen({String? userId}) async {
    final res = await http.get(
      Uri.parse('$baseUrl/user-items/last-seen'
          '${userId == null ? '' : '?user_id=$userId'}'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      if (data is Map && data['items'] is List) return data['items'] as List;
      if (data is List) return data;
    }
    return [];
  }

  /// What the camera heard today, summarised.
  ///
  /// Its own request rather than read off the timeline, for the reason the
  /// web gives: the card needs each conversation's event id to be able to ask
  /// for the words.
  static Future<List<dynamic>> getConversations({String? userId}) async {
    final res = await http.get(
      Uri.parse('$baseUrl/event-logs/conversations'
          '${userId == null ? '' : '?userId=$userId'}'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      if (data is Map && data['conversations'] is List) {
        return data['conversations'] as List;
      }
      if (data is List) return data;
    }
    return [];
  }

  /// The verbatim words of one conversation, asked for on purpose.
  ///
  /// Never served beside a summary: these are the words of a private
  /// conversation and they expire on the keyframe clock, so the screen offers
  /// this only when the list said has_transcript. Returns null for the
  /// ordinary 410 -- the words aged out between the list being drawn and the
  /// button being pressed -- which the caller shows as "the words have gone"
  /// rather than as a failure.
  static Future<String?> getConversationTranscript(String eventId, {String? userId}) async {
    final res = await http.get(
      Uri.parse('$baseUrl/event-logs/conversations/$eventId/transcript'
          '${userId == null ? '' : '?userId=$userId'}'),
      headers: _headers,
    );
    if (res.statusCode != 200) return null;
    final data = jsonDecode(res.body);
    final text = data is Map ? data['text'] : null;
    return (text is String && text.trim().isNotEmpty) ? text : null;
  }

  /// The last GPS fix. Used for the Home/Away pill and the caregiver's
  /// Location card.
  static Future<Map<String, dynamic>?> getLatestLocation({String? userId}) async {
    final res = await http.get(
      Uri.parse('$baseUrl/location/latest'
          '${userId == null ? '' : '?user_id=$userId'}'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is Map<String, dynamic> ? data : null;
    }
    return null;
  }

  static Future<List<dynamic>> getEventLogKeyframes({int limit = 50, String type = '', String? userId}) async {
    final res = await http.get(
      Uri.parse('$baseUrl/event-logs/keyframes?limit=$limit&type=$type'
          '${userId != null ? '&userId=$userId' : ''}'),
      headers: _headers,
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      return data is List ? data : [];
    }
    return [];
  }

  static Future<bool> toggleEventFlag(String eventId, bool isFlagged) async {
    try {
      final res = await http.patch(
        Uri.parse('$baseUrl/event-logs/$eventId/flag'),
        headers: _headers,
        body: jsonEncode({'is_flagged': isFlagged}),
      );
      return res.statusCode == 200;
    } catch (e) {
      return false;
    }
  }

  // ── Relationships ────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> confirmFace(
    String eventId, 
    String personName, 
    String relationshipType, {
    bool forceNew = false,
    String? mergeInto,
  }) async {
    final res = await http.post(
      Uri.parse('$baseUrl/relationships/confirm'),
      headers: _headers,
      body: jsonEncode({
        'eventId': eventId,
        'personName': personName,
        'relationshipType': relationshipType,
        'force_new': forceNew,
        if (mergeInto != null) 'merge_into': mergeInto,
      }),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> getAllRelationships({String? userId}) async {
    final query = userId != null ? '?userId=$userId' : '';
    final res = await http.get(Uri.parse('$baseUrl/relationships$query'), headers: _headers);
    if (res.statusCode == 200) {
      return {'statusCode': 200, 'data': jsonDecode(res.body)};
    }
    return {'statusCode': res.statusCode, 'data': []};
  }

  static Future<Map<String, dynamic>> mergeRelationships({required String sourceId, required String targetId}) async {
    final res = await http.post(
      Uri.parse('$baseUrl/relationships/merge'),
      headers: _headers,
      body: jsonEncode({
        'sourceId': sourceId,
        'targetId': targetId,
      }),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> getInteractions(String id) async {
    // A bounded wait: without it, a server the phone cannot reach (wrong Wi-Fi,
    // AP isolation) leaves the request hanging on the OS socket timeout -- a
    // minute or more of blank spinner. 12 s fails fast so the screen can say so.
    final res = await http
        .get(Uri.parse('$baseUrl/relationships/$id/interactions'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (res.statusCode == 200) {
      return {'statusCode': 200, 'data': jsonDecode(res.body)};
    }
    return {'statusCode': res.statusCode, 'data': {}};
  }

  static Future<Map<String, dynamic>> dismissFace(String eventId) async {
    final res = await http.post(
      Uri.parse('$baseUrl/relationships/dismiss'),
      headers: _headers,
      body: jsonEncode({'eventId': eventId}),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<Map<String, dynamic>> acknowledgeAction(String eventId) async {
    final res = await http.post(
      Uri.parse('$baseUrl/relationships/acknowledge'),
      headers: _headers,
      body: jsonEncode({'eventId': eventId}),
    );
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  // ── Home Location & Chat ──────────────────────────────────────────────────

  static Future<Map<String, dynamic>> setHomeLocation(double lat, double lng, {String? address}) async {
    final res = await http.put(
      Uri.parse('$baseUrl/users/me/home_location'),
      headers: _headers,
      body: jsonEncode({
        'lat': lat,
        'lng': lng,
        if (address != null) 'address': address,
      }),
    );
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      if (_user != null) {
        _user!['home_location'] = data['home_location'];
        await _prefs.setString('locus_user', jsonEncode(_user));
      }
      return {'statusCode': 200, 'data': data};
    }
    return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
  }

  static Future<List<dynamic>> getChatHistory(String otherUserId) async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/users/chat/$otherUserId'), headers: _headers);
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        return data is List ? data : [];
      }
    } catch (_) {}
    return [];
  }

  // ── User Items / Exemplar Gallery ─────────────────────────────────────────

  /// Re-read this account from the server and keep the cached copy in step.
  ///
  /// The stored user is written once at sign-in and then never refreshed, so
  /// every field on it ages -- including emergency_status, which decides
  /// whether the wearer's screen is showing a red EMERGENCY ACTIVE panel.
  /// Returns null if the request fails, so a caller can tell "no answer"
  /// apart from "answered false".
  static Future<Map<String, dynamic>?> refreshMe() async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/auth/me'), headers: _headers)
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      final me = body['user'] is Map
          ? Map<String, dynamic>.from(body['user'])
          : Map<String, dynamic>.from(body);
      _user = me;
      await _prefs.setString('locus_user', jsonEncode(me));
      return me;
    } catch (_) {
      return null;
    }
  }

  static Future<List<dynamic>> getUserItems({String? userId}) async {
    try {
      // Scoped like every sibling call. Without the id the server fell back to
      // the caregiver's FIRST monitored person, so the belongings card could
      // describe someone other than the person whose day was on screen.
      final query = userId != null ? '?userId=$userId' : '';
      final res = await http.get(Uri.parse('$baseUrl/user-items$query'), headers: _headers);
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        return data is List ? data : [];
      }
    } catch (e) {
      print('Error fetching user items: $e');
    }
    return [];
  }

  static Future<Map<String, dynamic>> enrollUserItem(String itemName, List<String> frames) async {
    try {
      final client = http.Client();
      try {
        final res = await client.post(
          Uri.parse('$baseUrl/user-items/enroll'),
          headers: _headers,
          body: jsonEncode({
            'item_name': itemName,
            'frames': frames,
          }),
        ).timeout(const Duration(seconds: 60));
        return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
      } finally {
        client.close();
      }
    } on TimeoutException {
      return {'statusCode': 408, 'data': {'error': 'Request timed out. Please try again.'}};
    } catch (e) {
      return {'statusCode': 500, 'data': {'error': e.toString()}};
    }
  }

  static Future<Map<String, dynamic>> updateUserItem(String id, String itemName) async {
    try {
      final res = await http.put(
        Uri.parse('$baseUrl/user-items/$id'),
        headers: _headers,
        body: jsonEncode({'item_name': itemName}),
      );
      return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
    } catch (e) {
      return {'statusCode': 500, 'data': {'error': e.toString()}};
    }
  }

  static Future<Map<String, dynamic>> deleteUserItem(String id) async {
    try {
      final res = await http.delete(
        Uri.parse('$baseUrl/user-items/$id'),
        headers: _headers,
      );
      return {'statusCode': res.statusCode, 'data': jsonDecode(res.body)};
    } catch (e) {
      return {'statusCode': 500, 'data': {'error': e.toString()}};
    }
  }
}
