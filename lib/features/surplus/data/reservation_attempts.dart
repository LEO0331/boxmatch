import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/id_utils.dart';
import '../../../core/utils/token_utils.dart';
import '../domain/surplus_exceptions.dart';

/// Retain one unresolved operation per authenticated owner/listing. Only a
/// hashed scope and random key are persisted; never a pickup code or token.
class ReservationAttempts {
  ReservationAttempts([this._prefs]);
  final SharedPreferences? _prefs;
  final Map<String, String> _memory = {};
  String _scope(String uid, String listingId) =>
      'boxmatch.reserve.v1.${hashToken(jsonEncode([uid, listingId]))}';

  String? _read(String scope) => _prefs?.getString(scope) ?? _memory[scope];

  bool pending(String uid, String listingId) =>
      _read(_scope(uid, listingId)) != null;

  Future<String> begin(String uid, String listingId, int qty) async {
    final scope = _scope(uid, listingId);
    final fingerprint = hashToken(jsonEncode([qty, true]));
    final existing = _read(scope);
    if (existing != null) {
      final parts = existing.split(':');
      if (parts.length != 2 || parts.first != fingerprint) {
        throw const ValidationException(
          'Resolve the previous reservation attempt first.',
        );
      }
      return parts.last;
    }
    final key = 'reserve_${randomId(length: 32)}';
    final value = '$fingerprint:$key';
    _memory[scope] = value;
    if (_prefs != null && !await _prefs.setString(scope, value)) {
      _memory.remove(scope);
      throw const ApiUnavailableException('Cannot save reservation attempt.');
    }
    return key;
  }

  Future<void> finish(String uid, String listingId, String key) async {
    final scope = _scope(uid, listingId);
    if (_read(scope)?.endsWith(':$key') != true) return;
    if (_prefs != null && !await _prefs.remove(scope)) return;
    _memory.remove(scope);
  }
}
