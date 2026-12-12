import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;

import '../domain/listing.dart';
import '../domain/listing_input.dart';
import '../domain/reservation.dart';
import '../domain/surplus_exceptions.dart';
import '../domain/venue.dart';
import 'reservation_attempts.dart';
import 'seed_venues.dart';
import 'surplus_repository.dart';

class FirestoreSurplusRepository
    implements
        SurplusRepository,
        RecipientReservationReadCache,
        ReservationRecovery {
  FirestoreSurplusRepository(
    this._firestore, {
    required String apiBaseUrl,
    http.Client? httpClient,
    Future<String?> Function()? idTokenProvider,
    String? Function()? currentRecipientUid,
    Stream<String?>? recipientUidChanges,
    bool directReservationReads = false,
    ReservationAttempts? reservationAttempts,
    Future<List<Reservation>> Function(String uid)? directReservationReader,
  }) : _apiBaseUrl = apiBaseUrl,
       _http = httpClient ?? http.Client(),
       _idTokenProvider = idTokenProvider,
       _currentRecipientUid = currentRecipientUid,
       _recipientUidChanges = recipientUidChanges,
       _directReservationReads = directReservationReads,
       _attempts = reservationAttempts ?? ReservationAttempts(),
       _directReservationReader = directReservationReader;

  final FirebaseFirestore _firestore;
  final String _apiBaseUrl;
  final http.Client _http;
  final Future<String?> Function()? _idTokenProvider;
  final String? Function()? _currentRecipientUid;
  final Stream<String?>? _recipientUidChanges;
  final bool _directReservationReads;
  final ReservationAttempts _attempts;
  final Set<String> _inFlightReservations = {};

  @override
  bool hasPendingReservation(String listingId) {
    final uid = currentRecipientUid;
    return uid != null && _attempts.pending(uid, listingId);
  }

  final Future<List<Reservation>> Function(String uid)?
  _directReservationReader;
  final Map<String, Reservation> _reservationCache = {};
  String? _cacheOwner;
  List<Reservation>? _recipientSnapshot;
  DateTime? _snapshotAt;
  Future<List<Reservation>>? _recipientPending;
  int _recipientGeneration = 0;
  static const _recipientCacheTtl = Duration(seconds: 30);
  static const _recipientReadTimeout = Duration(seconds: 8);

  @override
  String? get currentRecipientUid => _currentRecipientUid?.call();

  @override
  Stream<String?> get recipientUidChanges =>
      _recipientUidChanges ?? const Stream<String?>.empty();

  void _invalidateRecipientSnapshot() {
    _recipientGeneration++;
    _recipientSnapshot = null;
    _snapshotAt = null;
    _recipientPending = null;
  }

  void _syncRecipientOwner() {
    final uid = currentRecipientUid;
    if (_cacheOwner != uid) {
      _cacheOwner = uid;
      _invalidateRecipientSnapshot();
      _reservationCache.clear();
    }
  }

  @override
  List<Reservation>? cachedRecipientReservations(String claimerUid) {
    _syncRecipientOwner();
    final at = _snapshotAt;
    if (at != null && DateTime.now().difference(at) > _recipientCacheTtl) {
      _recipientSnapshot = null;
      _snapshotAt = null;
    }
    if (currentRecipientUid == null || currentRecipientUid != claimerUid) {
      return null;
    }
    return _recipientSnapshot
        ?.map((item) => item.at(DateTime.now()))
        .toList(growable: false);
  }

  static const Duration _defaultTimeout = Duration(seconds: 8);
  static const Set<int> _retryableStatusCodes = {408, 429, 500, 502, 503, 504};
  static const Duration _pollFastInterval = Duration(seconds: 8);
  static const Duration _pollMaxInterval = Duration(seconds: 60);
  static const Duration _pollErrorMaxInterval = Duration(seconds: 45);

  CollectionReference<Map<String, dynamic>> get _venuesRef =>
      _firestore.collection('venues');
  CollectionReference<Map<String, dynamic>> get _listingsRef =>
      _firestore.collection('listings');
  CollectionReference<Map<String, dynamic>> get _reservationsRef =>
      _firestore.collection('reservations');

  @override
  Stream<List<Venue>> watchVenues() {
    return _venuesRef.snapshots().map((snapshot) {
      final venues = snapshot.docs
          .map((doc) => Venue.fromMap(doc.data(), id: doc.id))
          .toList();

      if (venues.isEmpty) {
        final fallback = seededVenues.toList()
          ..sort((a, b) => a.name.compareTo(b.name));
        return fallback;
      }

      venues.sort((a, b) => a.name.compareTo(b.name));
      return venues;
    });
  }

  @override
  Stream<List<Listing>> watchActiveListings() {
    // Public browse is a bounded earliest-expiry window; detail links still
    // read an exact document. Re-subscription refreshes the time predicate.
    return _listingsRef
        .where('status', whereIn: const ['active', 'reserved', 'completed'])
        .where('expiresAt', isGreaterThan: Timestamp.fromDate(DateTime.now()))
        .orderBy('expiresAt')
        .limit(100)
        .snapshots()
        .map((snapshot) {
          final now = DateTime.now();
          final listings =
              snapshot.docs
                  .map((doc) => Listing.fromMap(doc.data(), id: doc.id))
                  .where(
                    (listing) =>
                        listing.expiresAt.isAfter(now) &&
                        (listing.resolvedStatus(now) == ListingStatus.active ||
                            listing.resolvedStatus(now) ==
                                ListingStatus.reserved),
                  )
                  .toList()
                ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
          return listings;
        });
  }

  @override
  Stream<Listing?> watchListing(String listingId) {
    return _listingsRef.doc(listingId).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) {
        return null;
      }
      return Listing.fromMap(doc.data()!, id: doc.id);
    });
  }

  @override
  Stream<Reservation?> watchReservation(String reservationId) {
    _syncRecipientOwner();
    final docStream = _reservationsRef
        .doc(reservationId)
        .snapshots()
        .map((doc) {
          if (!doc.exists || doc.data() == null) {
            return null;
          }
          final reservation = Reservation.fromMap(
            doc.data()!,
            id: doc.id,
          ).at(DateTime.now());
          if (_currentRecipientUid != null &&
              currentRecipientUid != reservation.claimerUid) {
            return null;
          }
          _reservationCache[reservation.id] = reservation;
          return reservation;
        })
        .handleError((error, stackTrace) {
          // If client auth is unavailable, Firestore read can fail (permission-denied).
          // Keep UI alive with cached reservation from reserve API response.
        });

    final cached = _reservationCache[reservationId];
    if (cached != null &&
        (_currentRecipientUid == null ||
            currentRecipientUid == cached.claimerUid)) {
      return Stream<Reservation?>.multi((controller) {
        if (_currentRecipientUid == null ||
            currentRecipientUid == cached.claimerUid) {
          controller.add(cached.at(DateTime.now()));
        }
        final sub = docStream.listen(controller.add, onDone: controller.close);
        controller.onCancel = sub.cancel;
      });
    }

    return docStream;
  }

  @override
  Stream<List<Reservation>> watchReservationsForListing({
    required String listingId,
    required String token,
  }) async* {
    final isAllowed = await canEditListing(listingId: listingId, token: token);
    if (!isAllowed) {
      throw const PermissionDeniedException('Invalid edit token.');
    }

    var hasEmitted = false;
    var unchangedRounds = 0;
    var consecutiveErrors = 0;
    var previousFingerprint = '';

    while (true) {
      try {
        final reservations = await _fetchEnterpriseReservations(
          listingId: listingId,
          token: token,
        );
        final fingerprint = _reservationsFingerprint(reservations);
        final hasChanged = !hasEmitted || fingerprint != previousFingerprint;

        if (hasChanged) {
          yield reservations;
          hasEmitted = true;
          previousFingerprint = fingerprint;
          unchangedRounds = 0;
        } else {
          unchangedRounds++;
        }

        consecutiveErrors = 0;
        await Future<void>.delayed(_pollIntervalForUnchanged(unchangedRounds));
      } on PermissionDeniedException {
        rethrow;
      } on SurplusException {
        consecutiveErrors++;
        await Future<void>.delayed(_pollIntervalForErrors(consecutiveErrors));
      }
    }
  }

  @override
  Future<bool> canEditListing({
    required String listingId,
    required String token,
  }) async {
    try {
      final response = await _postJson(
        '/enterprise/listings/$listingId/validate-token',
        {'token': token},
        maxAttempts: 3,
      );
      return response['ok'] == true;
    } on PermissionDeniedException {
      return false;
    } on SurplusException {
      rethrow;
    }
  }

  @override
  Future<CreatedListingResult> createListing(ListingInput input) async {
    _validateInput(input);

    final response = await _postJson('/enterprise/listings/create', {
      'data': _listingInputToApiData(input),
    }, includeAuth: true);

    final listingId = response['listingId'] as String?;
    final token = response['token'] as String?;
    if (listingId == null || token == null) {
      throw const ValidationException('Invalid create response from server.');
    }

    return CreatedListingResult(listingId: listingId, editToken: token);
  }

  @override
  Future<void> updateListing({
    required String listingId,
    required String token,
    required ListingInput input,
  }) async {
    _validateInput(input);

    await _postJson('/enterprise/listings/$listingId/update', {
      'token': token,
      'data': _listingInputToApiData(input),
    });
  }

  @override
  Future<String> rotateEditToken({
    required String listingId,
    required String token,
  }) async {
    final response = await _postJson(
      '/enterprise/listings/$listingId/rotate-token',
      {'token': token},
    );

    final nextToken = response['token'] as String?;
    if (nextToken == null || nextToken.isEmpty) {
      throw const ValidationException('Failed to rotate token.');
    }
    return nextToken;
  }

  @override
  Future<void> revokeEditToken({
    required String listingId,
    required String token,
  }) async {
    await _postJson('/enterprise/listings/$listingId/revoke-token', {
      'token': token,
    });
  }

  @override
  Future<Reservation> reserveListing({
    required String listingId,
    required String claimerUid,
    required int qty,
    required bool disclaimerAccepted,
  }) async {
    if (!disclaimerAccepted) {
      throw const ValidationException(
        'Please accept the disclaimer before reserving.',
      );
    }
    if (_currentRecipientUid != null && currentRecipientUid != claimerUid) {
      throw const PermissionDeniedException('Recipient identity unavailable.');
    }
    final scope = jsonEncode([claimerUid, listingId]);
    if (!_inFlightReservations.add(scope)) {
      throw const ValidationException('Reservation already in progress.');
    }
    try {
      final key = await _attempts.begin(claimerUid, listingId, qty);
      final response = await _postJson(
        '/recipient/listings/$listingId/reserve',
        {
          'claimerUid': claimerUid,
          'qty': qty,
          'disclaimerAccepted': disclaimerAccepted,
          'idempotencyKey': key,
        },
        maxAttempts: 3,
        includeAuth: true,
        boundAuth: true,
        expectedRecipientUid: claimerUid,
      );
      final raw = response['reservation'];
      if (raw is! Map) {
        throw const ValidationException(
          'Invalid reservation response from server.',
        );
      }
      final map = Map<String, dynamic>.from(raw);
      final id = map.remove('id') as String? ?? '';
      if (id.isEmpty) {
        throw const ValidationException('Reservation response missing id.');
      }
      final reservation = Reservation.fromMap(map, id: id).at(DateTime.now());
      if (reservation.claimerUid != claimerUid ||
          reservation.listingId != listingId ||
          reservation.qty != qty ||
          (_currentRecipientUid != null && currentRecipientUid != claimerUid)) {
        throw const PermissionDeniedException(
          'Unexpected reservation outcome.',
        );
      }
      await _attempts.finish(claimerUid, listingId, key);
      _syncRecipientOwner();
      _invalidateRecipientSnapshot();
      if (_currentRecipientUid == null ||
          currentRecipientUid == reservation.claimerUid) {
        _reservationCache[id] = reservation;
      }
      return reservation;
    } finally {
      _inFlightReservations.remove(scope);
    }
  }

  @override
  Future<List<Reservation>> listRecipientReservations({
    required String claimerUid,
  }) {
    _syncRecipientOwner();
    if (_currentRecipientUid != null &&
        (claimerUid.isEmpty || currentRecipientUid != claimerUid)) {
      return Future.error(
        const PermissionDeniedException('Recipient identity unavailable.'),
      );
    }
    final existing = _recipientPending;
    if (existing != null && _cacheOwner == claimerUid) return existing;
    final generation = _recipientGeneration;
    late final Future<List<Reservation>> pending;
    pending = _readRecipientReservations(claimerUid)
        .then((reservations) {
          if (_currentRecipientUid != null &&
              currentRecipientUid != claimerUid) {
            throw const PermissionDeniedException(
              'Recipient identity changed.',
            );
          }
          if (generation == _recipientGeneration && _cacheOwner == claimerUid) {
            _recipientSnapshot = List.unmodifiable(reservations);
            _snapshotAt = DateTime.now();
            for (final reservation in reservations) {
              _reservationCache[reservation.id] = reservation;
            }
          }
          return reservations;
        })
        .catchError((Object error, StackTrace stackTrace) {
          if (generation == _recipientGeneration && _cacheOwner == claimerUid) {
            _recipientSnapshot = null;
            _snapshotAt = null;
          }
          Error.throwWithStackTrace(error, stackTrace);
        })
        .whenComplete(() {
          if (identical(_recipientPending, pending)) _recipientPending = null;
        });
    if (_cacheOwner == claimerUid) _recipientPending = pending;
    return pending;
  }

  Future<List<Reservation>> _queryRecipientReservations(
    String claimerUid,
  ) async {
    final snapshot = await _reservationsRef
        .where('claimerUid', isEqualTo: claimerUid)
        .get(const GetOptions(source: Source.server));
    return snapshot.docs
        .map(
          (doc) =>
              Reservation.fromMap(doc.data(), id: doc.id).at(DateTime.now()),
        )
        .toList();
  }

  Future<List<Reservation>> _readRecipientReservations(
    String claimerUid,
  ) async {
    if (_directReservationReads) {
      // The authenticated Firebase UID is authoritative, never a local fallback
      // ID. The Firestore rule independently enforces ownership on every query.
      if (currentRecipientUid == null || currentRecipientUid != claimerUid) {
        throw const PermissionDeniedException(
          'Recipient identity unavailable.',
        );
      }
      try {
        final read = _directReservationReader ?? _queryRecipientReservations;
        final reservations = (await read(
          claimerUid,
        ).timeout(_recipientReadTimeout)).toList();
        if (reservations.any(
          (reservation) => reservation.claimerUid != claimerUid,
        )) {
          throw const PermissionDeniedException(
            'Unexpected reservation owner.',
          );
        }
        reservations.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return reservations;
      } on FirebaseException catch (error) {
        if (error.code == 'permission-denied' ||
            error.code == 'unauthenticated') {
          throw const PermissionDeniedException('Reservation access denied.');
        }
        throw const ApiUnavailableException('Cannot load reservations.');
      } on TimeoutException {
        throw const ApiUnavailableException('Cannot load reservations.');
      }
    }
    // Rollback path only: keep the existing token-protected API contract.
    final response = await _postJson(
      '/recipient/reservations/list',
      {'claimerUid': claimerUid},
      maxAttempts: 2,
      includeAuth: true,
      boundAuth: true,
    );
    final raw = response['reservations'];
    if (raw is! List) {
      throw const ValidationException('Invalid reservation list response.');
    }
    final reservations = raw.whereType<Map>().map((entry) {
      final map = Map<String, dynamic>.from(entry);
      final id = map.remove('id') as String? ?? '';
      final reservation = Reservation.fromMap(map, id: id);
      if (reservation.claimerUid != claimerUid) {
        throw const PermissionDeniedException('Unexpected reservation owner.');
      }
      return reservation;
    }).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return reservations;
  }

  @override
  Future<void> cancelReservation({
    required String reservationId,
    required String claimerUid,
  }) async {
    await _postJson(
      '/recipient/reservations/$reservationId/cancel',
      {'claimerUid': claimerUid},
      maxAttempts: 3,
      includeAuth: true,
    );
    _syncRecipientOwner();
    _invalidateRecipientSnapshot();
    final cached = _reservationCache[reservationId];
    if (cached != null && cached.status == ReservationStatus.reserved) {
      _reservationCache[reservationId] = cached.copyWith(
        status: ReservationStatus.cancelled,
      );
    }
  }

  @override
  Future<void> confirmPickup({
    required String listingId,
    required String reservationId,
    required String token,
    required String pickupCode,
  }) async {
    await _postJson('/enterprise/listings/$listingId/confirm-pickup', {
      'token': token,
      'reservationId': reservationId,
      'pickupCode': pickupCode,
    }, maxAttempts: 3);
    _invalidateRecipientSnapshot();
    _reservationCache.remove(reservationId);
  }

  @override
  Future<void> refreshAvailability() async {
    // Availability is derived from timestamps on read. The API is the only
    // authority for business mutations; refreshing never writes Firestore.
  }

  @override
  Future<void> addAbuseSignal({
    required String listingId,
    required String claimerUid,
    required String reason,
  }) async {
    await _postJson(
      '/recipient/listings/$listingId/report-abuse',
      {'claimerUid': claimerUid, 'reason': reason},
      maxAttempts: 3,
      includeAuth: true,
    );
  }

  void _validateInput(ListingInput input) {
    if (!input.disclaimerAccepted) {
      throw const ValidationException(
        'Please accept the food safety disclaimer.',
      );
    }
    if (input.venueId.isEmpty) {
      throw const ValidationException('Please select a venue.');
    }
    if (input.quantityTotal <= 0) {
      throw const ValidationException('Quantity must be at least 1.');
    }
    if (!input.pickupEndAt.isAfter(input.pickupStartAt)) {
      throw const ValidationException(
        'Pickup end time must be after start time.',
      );
    }
    if (!input.expiresAt.isAfter(input.pickupStartAt)) {
      throw const ValidationException(
        'Expiry time must be after pickup start time.',
      );
    }
  }

  Map<String, dynamic> _listingInputToApiData(ListingInput input) {
    return {
      'venueId': input.venueId,
      'pickupPointText': input.pickupPointText,
      'itemType': input.itemType,
      'description': input.description,
      'quantityTotal': input.quantityTotal,
      'pickupStartAt': input.pickupStartAt.toUtc().toIso8601String(),
      'pickupEndAt': input.pickupEndAt.toUtc().toIso8601String(),
      'expiresAt': input.expiresAt.toUtc().toIso8601String(),
      'displayNameOptional': input.displayNameOptional,
      'templateId': input.templateId,
      'visibility': input.visibility.name,
    };
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> payload, {
    int maxAttempts = 1,
    bool includeAuth = false,
    bool boundAuth = false,
    String? expectedRecipientUid,
  }) async {
    final uri = Uri.parse('${_apiBaseUrl.replaceAll(RegExp(r'/+$'), '')}$path');
    if (maxAttempts < 1) {
      maxAttempts = 1;
    }

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        if (expectedRecipientUid != null &&
            _currentRecipientUid != null &&
            currentRecipientUid != expectedRecipientUid) {
          throw const PermissionDeniedException('Recipient identity changed.');
        }
        final headers = await _buildHeaders(
          includeAuth: includeAuth,
          boundAuth: boundAuth,
        );
        if (expectedRecipientUid != null &&
            _currentRecipientUid != null &&
            (currentRecipientUid != expectedRecipientUid ||
                !headers.containsKey('authorization'))) {
          throw const PermissionDeniedException(
            'Recipient identity unavailable.',
          );
        }
        final response = await _http
            .post(uri, headers: headers, body: jsonEncode(payload))
            .timeout(_defaultTimeout);

        Map<String, dynamic> body = const {};
        if (response.body.isNotEmpty) {
          try {
            final decoded = jsonDecode(response.body);
            if (decoded is Map<String, dynamic>) {
              body = decoded;
            }
          } on FormatException {
            // Some upstream/proxy failures may return HTML/plain text.
            // Keep body empty and continue with status-based handling below.
          }
        }

        if (response.statusCode >= 200 && response.statusCode < 300) {
          return body;
        }

        if (_retryableStatusCodes.contains(response.statusCode) &&
            attempt < maxAttempts) {
          await Future<void>.delayed(_retryDelay(attempt));
          continue;
        }

        final message = (body['error'] as String?)?.trim();
        final resolvedMessage = (message != null && message.isNotEmpty)
            ? message
            : 'Request failed with status ${response.statusCode}.';

        if (response.statusCode == 403) {
          throw PermissionDeniedException(resolvedMessage);
        }
        if (response.statusCode >= 500) {
          throw const ApiUnavailableException('Cannot reach API');
        }
        throw ValidationException(resolvedMessage);
      } on TimeoutException {
        if (attempt < maxAttempts) {
          await Future<void>.delayed(_retryDelay(attempt));
          continue;
        }
        throw const ApiUnavailableException('Cannot reach API');
      } on http.ClientException {
        if (attempt < maxAttempts) {
          await Future<void>.delayed(_retryDelay(attempt));
          continue;
        }
        throw const ApiUnavailableException('Cannot reach API');
      } on FormatException {
        if (attempt < maxAttempts) {
          await Future<void>.delayed(_retryDelay(attempt));
          continue;
        }
        throw const ApiUnavailableException('Cannot reach API');
      }
    }

    throw const ValidationException('Request failed.');
  }

  Future<Map<String, String>> _buildHeaders({
    required bool includeAuth,
    bool boundAuth = false,
  }) async {
    final headers = <String, String>{'content-type': 'application/json'};
    final tokenProvider = _idTokenProvider;
    if (!includeAuth || tokenProvider == null) {
      return headers;
    }

    try {
      final token = await (boundAuth
          ? tokenProvider.call().timeout(const Duration(seconds: 4))
          : tokenProvider.call());
      if (token != null && token.isNotEmpty) {
        headers['authorization'] = 'Bearer $token';
      }
    } catch (_) {
      // Token acquisition failures should not block legacy compatibility mode.
    }
    return headers;
  }

  Duration _retryDelay(int attempt) {
    switch (attempt) {
      case 1:
        return const Duration(milliseconds: 300);
      case 2:
        return const Duration(milliseconds: 800);
      default:
        return const Duration(milliseconds: 1500);
    }
  }

  Duration _pollIntervalForUnchanged(int unchangedRounds) {
    if (unchangedRounds <= 0) {
      return _pollFastInterval;
    }

    final multiplier = 1 << unchangedRounds;
    final next = Duration(
      milliseconds: _pollFastInterval.inMilliseconds * multiplier,
    );
    if (next > _pollMaxInterval) {
      return _pollMaxInterval;
    }
    return next;
  }

  Duration _pollIntervalForErrors(int consecutiveErrors) {
    if (consecutiveErrors <= 0) {
      return _pollFastInterval;
    }

    final multiplier = 1 << (consecutiveErrors - 1);
    final next = Duration(
      milliseconds: _pollFastInterval.inMilliseconds * multiplier,
    );
    if (next > _pollErrorMaxInterval) {
      return _pollErrorMaxInterval;
    }
    return next;
  }

  String _reservationsFingerprint(List<Reservation> reservations) {
    final buffer = StringBuffer();
    for (final reservation in reservations) {
      buffer
        ..write(reservation.id)
        ..write('|')
        ..write(reservation.status.name)
        ..write('|')
        ..write(reservation.qty)
        ..write('|')
        ..write(reservation.createdAt.toUtc().microsecondsSinceEpoch)
        ..write(';');
    }
    return buffer.toString();
  }

  Future<List<Reservation>> _fetchEnterpriseReservations({
    required String listingId,
    required String token,
  }) async {
    final response = await _postJson(
      '/enterprise/listings/$listingId/reservations',
      {'token': token},
      maxAttempts: 3,
    );
    final raw = response['reservations'];
    if (raw is! List) {
      return const <Reservation>[];
    }

    final reservations = raw.whereType<Map>().map((entry) {
      final map = Map<String, dynamic>.from(entry);
      final id = map.remove('id') as String? ?? '';
      return Reservation.fromMap(map, id: id);
    }).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return reservations;
  }
}
