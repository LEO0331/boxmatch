import 'dart:async';

import '../../../core/utils/id_utils.dart';
import '../../../core/utils/token_utils.dart';
import '../domain/inventory.dart';
import '../domain/listing.dart';
import '../domain/listing_input.dart';
import '../domain/reservation.dart';
import '../domain/surplus_exceptions.dart';
import '../domain/venue.dart';
import 'seed_venues.dart';
import 'surplus_repository.dart';

class InMemorySurplusRepository implements SurplusRepository {
  InMemorySurplusRepository({DateTime Function()? now})
    : _now = now ?? DateTime.now {
    for (final venue in seededVenues) {
      _venues[venue.id] = venue;
    }
    _emitAll();
  }

  final DateTime Function() _now;
  final Map<String, Venue> _venues = {};
  final Map<String, Listing> _listings = {};
  final Map<String, _ListingCredential> _credentials = {};
  final Map<String, Reservation> _reservations = {};
  final Map<String, String> _abuseSignals = {};

  final _venuesController = StreamController<List<Venue>>.broadcast();
  final _listingsController = StreamController<List<Listing>>.broadcast();
  final _reservationsController =
      StreamController<List<Reservation>>.broadcast();

  Future<void> ensureSeedData() async {
    _emitVenues();
  }

  @override
  Stream<List<Venue>> watchVenues() async* {
    yield _sortedVenues();
    yield* _venuesController.stream;
  }

  @override
  Stream<List<Listing>> watchActiveListings() async* {
    yield _activeListings();
    yield* _listingsController.stream.map((_) => _activeListings());
  }

  @override
  Stream<Listing?> watchListing(String listingId) async* {
    yield _listings[listingId];
    yield* _listingsController.stream.map((_) => _listings[listingId]);
  }

  @override
  Stream<Reservation?> watchReservation(String reservationId) async* {
    yield _reservations[reservationId]?.at(_now());
    yield* _reservationsController.stream.map(
      (_) => _reservations[reservationId]?.at(_now()),
    );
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
    yield _reservationsByListing(listingId);
    yield* _reservationsController.stream.map((_) {
      if (!(_credentials[listingId]?.verifies(token) ?? false)) {
        throw const PermissionDeniedException('Invalid edit token.');
      }
      return _reservationsByListing(listingId);
    });
  }

  @override
  Future<bool> canEditListing({
    required String listingId,
    required String token,
  }) async {
    return _listings.containsKey(listingId) &&
        (_credentials[listingId]?.verifies(token) ?? false);
  }

  @override
  Future<CreatedListingResult> createListing(ListingInput input) async {
    _validateInput(input);
    final now = _now();
    final listingId = randomId();
    final token = generateEditToken();
    final listing = Listing(
      id: listingId,
      venueId: input.venueId,
      pickupPointText: input.pickupPointText,
      itemType: input.itemType,
      description: input.description,
      quantityTotal: input.quantityTotal,
      quantityRemaining: input.quantityTotal,
      price: input.price,
      currency: input.currency,
      pickupStartAt: input.pickupStartAt,
      pickupEndAt: input.pickupEndAt,
      expiresAt: input.expiresAt,
      displayNameOptional: input.displayNameOptional,
      templateId: input.templateId,
      visibility: input.visibility,
      status: ListingStatus.active,
      createdAt: now,
      updatedAt: now,
    );

    _credentials[listingId] = _ListingCredential(hashToken(token));
    _listings[listingId] = listing;
    _emitListings();

    return CreatedListingResult(listingId: listingId, editToken: token);
  }

  @override
  Future<void> updateListing({
    required String listingId,
    required String token,
    required ListingInput input,
  }) async {
    _validateInput(input);
    final listing = _listings[listingId];
    if (listing == null) {
      throw const ValidationException('Listing not found.');
    }
    _ensureEditable(listing, token);

    final safeRemaining = listing.inventory.resize(input.quantityTotal);
    if (safeRemaining == null) {
      throw const ValidationException(
        'Quantity cannot be lower than allocated stock.',
      );
    }
    final deadlineChanged = !listing.expiresAt.isAtSameMomentAs(
      input.expiresAt,
    );
    if (deadlineChanged && listing.inventory.allocated > 0) {
      throw const ValidationException(
        'Expiry cannot change after stock is allocated.',
      );
    }
    final now = _now();
    final pending = _hasUnfulfilled(listingId);
    final status = _listingStatus(
      listing,
      safeRemaining,
      input.expiresAt,
      now,
      hasUnfulfilled: safeRemaining == 0 ? pending : null,
      renew: deadlineChanged && listing.inventory.allocated == 0,
    );
    _listings[listingId] = listing.copyWith(
      venueId: input.venueId,
      pickupPointText: input.pickupPointText,
      itemType: input.itemType,
      description: input.description,
      quantityTotal: input.quantityTotal,
      quantityRemaining: safeRemaining,
      price: input.price,
      currency: input.currency,
      pickupStartAt: input.pickupStartAt,
      pickupEndAt: input.pickupEndAt,
      expiresAt: input.expiresAt,
      displayNameOptional: input.displayNameOptional,
      templateId: input.templateId,
      visibility: input.visibility,
      updatedAt: now,
      status: status,
    );
    await refreshAvailability();
    _emitListings();
  }

  @override
  Future<String> rotateEditToken({
    required String listingId,
    required String token,
  }) async {
    final listing = _listings[listingId];
    if (listing == null) {
      throw const ValidationException('Listing not found.');
    }
    _ensureEditable(listing, token);

    final nextToken = generateEditToken();
    _credentials[listingId] = _ListingCredential(hashToken(nextToken));
    _emitReservations();
    return nextToken;
  }

  @override
  Future<void> revokeEditToken({
    required String listingId,
    required String token,
  }) async {
    final listing = _listings[listingId];
    if (listing == null) {
      throw const ValidationException('Listing not found.');
    }
    _ensureEditable(listing, token);

    _credentials.remove(listingId);
    _emitReservations();
  }

  @override
  Future<Reservation> reserveListing({
    required String listingId,
    required String claimerUid,
    required int qty,
    required bool disclaimerAccepted,
  }) async {
    if (!Inventory.isPositiveQuantity(qty)) {
      throw const ValidationException('Quantity must be at least 1.');
    }
    if (!disclaimerAccepted) {
      throw const ValidationException(
        'Please accept the disclaimer before reserving.',
      );
    }

    final listing = _listings[listingId];
    if (listing == null) {
      throw const ValidationException('Listing not found.');
    }

    final now = _now();
    final status = listing.resolvedStatus(now);
    final updatedRemaining = listing.inventory.allocate(qty);
    if (status != ListingStatus.active || updatedRemaining == null) {
      await addAbuseSignal(
        listingId: listingId,
        claimerUid: claimerUid,
        reason: 'reserve_failed_unavailable',
      );
      throw const ValidationException('This listing is no longer available.');
    }

    final updatedStatus = updatedRemaining == 0
        ? ListingStatus.reserved
        : ListingStatus.active;
    _listings[listingId] = listing.copyWith(
      quantityRemaining: updatedRemaining,
      status: updatedStatus,
      updatedAt: now,
    );

    final reservation = Reservation(
      id: randomId(),
      listingId: listingId,
      claimerUid: claimerUid,
      qty: qty,
      pickupCode: randomDigits(length: 4),
      status: ReservationStatus.reserved,
      createdAt: now,
      expiresAt: listing.expiresAt,
    );

    _reservations[reservation.id] = reservation;
    _emitListings();
    _emitReservations();
    return reservation;
  }

  @override
  Future<List<Reservation>> listRecipientReservations({
    required String claimerUid,
  }) async {
    final items =
        _reservations.values
            .where((item) => item.claimerUid == claimerUid)
            .map((item) => item.at(_now()))
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return items;
  }

  @override
  Future<void> cancelReservation({
    required String reservationId,
    required String claimerUid,
  }) async {
    final reservation = _reservations[reservationId];
    if (reservation == null) {
      throw const ValidationException('Reservation not found.');
    }
    if (reservation.claimerUid != claimerUid) {
      throw const PermissionDeniedException(
        'Reservation does not belong to you.',
      );
    }
    if (reservation.status == ReservationStatus.cancelled) return;
    if (reservation.resolvedStatus(_now()) != ReservationStatus.reserved) {
      throw const ValidationException('Reservation is not active.');
    }

    final listing = _listings[reservation.listingId];
    if (listing == null) {
      throw const ValidationException('Listing not found.');
    }

    final now = _now();
    final nextRemaining = listing.inventory.release(reservation.qty);
    if (nextRemaining == null) {
      throw const ValidationException('Invalid stored inventory.');
    }
    final nextStatus = _listingStatus(
      listing,
      nextRemaining,
      listing.expiresAt,
      now,
    );

    _reservations[reservationId] = reservation.copyWith(
      status: ReservationStatus.cancelled,
    );
    _listings[listing.id] = listing.copyWith(
      quantityRemaining: nextRemaining,
      status: nextStatus,
      updatedAt: now,
    );

    _emitReservations();
    _emitListings();
  }

  @override
  Future<void> confirmPickup({
    required String listingId,
    required String reservationId,
    required String token,
    required String pickupCode,
  }) async {
    final listing = _listings[listingId];
    if (listing == null) {
      throw const ValidationException('Listing not found.');
    }
    _ensureEditable(listing, token);

    final reservation = _reservations[reservationId];
    if (reservation == null || reservation.listingId != listingId) {
      throw const ValidationException('Reservation not found.');
    }
    if (reservation.pickupCode != pickupCode) {
      await addAbuseSignal(
        listingId: listingId,
        claimerUid: reservation.claimerUid,
        reason: 'pickup_code_mismatch',
      );
      throw const ValidationException('Pickup code does not match.');
    }

    if (reservation.status == ReservationStatus.completed) return;
    if (reservation.resolvedStatus(_now()) != ReservationStatus.reserved ||
        listing.status == ListingStatus.expired ||
        listing.isExpiredAt(_now())) {
      throw const ValidationException('Reservation is not active.');
    }
    _reservations[reservationId] = reservation.copyWith(
      status: ReservationStatus.completed,
    );
    final now = _now();
    _listings[listingId] = listing.copyWith(
      status: _listingStatus(
        listing,
        listing.quantityRemaining,
        listing.expiresAt,
        now,
        hasUnfulfilled: listing.quantityRemaining == 0
            ? _hasUnfulfilled(listingId)
            : null,
      ),
      updatedAt: now,
    );
    _emitReservations();
    _emitListings();
  }

  @override
  Future<void> refreshAvailability() async {
    final now = _now();
    var updates = 0;

    for (final entry in _listings.entries.toList()) {
      final listing = entry.value;
      final resolved = listing.resolvedStatus(now);
      if (resolved != listing.status) {
        _listings[entry.key] = listing.copyWith(
          status: resolved,
          updatedAt: now,
        );
        updates++;
      }
    }

    for (final entry in _reservations.entries.toList()) {
      final reservation = entry.value;
      if (reservation.status == ReservationStatus.reserved &&
          (reservation.expiresAt.isBefore(now) ||
              reservation.expiresAt.isAtSameMomentAs(now))) {
        _reservations[entry.key] = reservation.copyWith(
          status: ReservationStatus.expired,
        );
        updates++;
      }
    }

    if (updates > 0) {
      _emitListings();
      _emitReservations();
    }
  }

  @override
  Future<void> addAbuseSignal({
    required String listingId,
    required String claimerUid,
    required String reason,
  }) async {
    _abuseSignals[randomId()] =
        '$listingId|$claimerUid|$reason|${_now().toIso8601String()}';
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
    if (!Inventory.isPositiveQuantity(input.quantityTotal)) {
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

  void _ensureEditable(Listing listing, String token) {
    if (!(_credentials[listing.id]?.verifies(token) ?? false)) {
      throw const PermissionDeniedException('Invalid edit token.');
    }
  }

  bool _hasUnfulfilled(String listingId) => _reservations.values.any(
    (r) =>
        r.listingId == listingId &&
        (r.status == ReservationStatus.reserved ||
            r.status == ReservationStatus.expired),
  );

  ListingStatus _listingStatus(
    Listing listing,
    int remaining,
    DateTime expiresAt,
    DateTime now, {
    bool? hasUnfulfilled,
    bool renew = false,
  }) {
    if (remaining == 0 &&
        (hasUnfulfilled == false ||
            (hasUnfulfilled == null &&
                listing.status == ListingStatus.completed))) {
      return ListingStatus.completed;
    }
    if ((!renew && listing.status == ListingStatus.expired) ||
        !expiresAt.isAfter(now)) {
      return ListingStatus.expired;
    }
    return remaining == 0 ? ListingStatus.reserved : ListingStatus.active;
  }

  List<Venue> _sortedVenues() {
    final items = _venues.values.toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return items;
  }

  List<Listing> _activeListings() {
    final now = _now();
    final items =
        _listings.values
            .where(
              (item) =>
                  item.resolvedStatus(now) == ListingStatus.active ||
                  item.resolvedStatus(now) == ListingStatus.reserved,
            )
            .where((item) => item.expiresAt.isAfter(now))
            .toList()
          ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
    return items;
  }

  List<Reservation> _reservationsByListing(String listingId) {
    final items =
        _reservations.values
            .where((r) => r.listingId == listingId)
            .map((r) => r.at(_now()))
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return items;
  }

  void _emitAll() {
    _emitVenues();
    _emitListings();
    _emitReservations();
  }

  void _emitVenues() {
    _venuesController.add(_sortedVenues());
  }

  void _emitListings() {
    _listingsController.add(_listings.values.toList());
  }

  void _emitReservations() {
    _reservationsController.add(_reservations.values.toList());
  }
}

/// Demo-only credential, never part of a public Listing or its serializer.
final class _ListingCredential {
  const _ListingCredential(this.hash);
  final String hash;
  bool verifies(String token) => verifyTokenHash(token: token, hash: hash);
}
