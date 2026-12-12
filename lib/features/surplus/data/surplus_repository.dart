import '../domain/listing.dart';
import '../domain/listing_input.dart';
import '../domain/reservation.dart';
import '../domain/venue.dart';

abstract interface class SurplusRepository {
  Stream<List<Venue>> watchVenues();

  Stream<List<Listing>> watchActiveListings();

  Stream<Listing?> watchListing(String listingId);

  Stream<Reservation?> watchReservation(String reservationId);

  Stream<List<Reservation>> watchReservationsForListing({
    required String listingId,
    required String token,
  });

  Future<bool> canEditListing({
    required String listingId,
    required String token,
  });

  Future<CreatedListingResult> createListing(ListingInput input);

  Future<void> updateListing({
    required String listingId,
    required String token,
    required ListingInput input,
  });

  Future<String> rotateEditToken({
    required String listingId,
    required String token,
  });

  Future<void> revokeEditToken({
    required String listingId,
    required String token,
  });

  Future<Reservation> reserveListing({
    required String listingId,
    required String claimerUid,
    required int qty,
    required bool disclaimerAccepted,
  });

  Future<List<Reservation>> listRecipientReservations({
    required String claimerUid,
  });

  Future<void> cancelReservation({
    required String reservationId,
    required String claimerUid,
  });

  Future<void> confirmPickup({
    required String listingId,
    required String reservationId,
    required String token,
    required String pickupCode,
  });

  /// Refresh derived availability without writing public Firestore documents.
  Future<void> refreshAvailability();

  Future<void> addAbuseSignal({
    required String listingId,
    required String claimerUid,
    required String reason,
  });
}

// Optional capability for an authenticated repository. Never persist pickup
// codes in browser storage, and never return a snapshot for another identity.
abstract interface class RecipientReservationReadCache {
  String? get currentRecipientUid;
  Stream<String?> get recipientUidChanges;
  List<Reservation>? cachedRecipientReservations(String claimerUid);
}

/// Optional capability for recovering an unresolved reservation submission.
abstract interface class ReservationRecovery {
  bool hasPendingReservation(String listingId);
}
