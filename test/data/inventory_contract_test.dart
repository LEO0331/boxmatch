import 'dart:convert';
import 'dart:io';

import 'package:boxmatch/features/surplus/data/in_memory_surplus_repository.dart';
import 'package:boxmatch/features/surplus/domain/listing_input.dart';
import 'package:boxmatch/features/surplus/domain/listing_visibility.dart';
import 'package:boxmatch/features/surplus/domain/reservation.dart';
import 'package:boxmatch/features/surplus/domain/surplus_exceptions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final contract =
      jsonDecode(File('contracts/inventory-lifecycle.json').readAsStringSync())
          as Map<String, dynamic>;
  final now = DateTime.utc(2026, 12, 12, 9);
  ListingInput input(int total) => ListingInput(
    venueId: 'venue-1',
    pickupPointText: 'Booth A',
    itemType: 'Lunchbox',
    description: 'Shared inventory contract',
    quantityTotal: total,
    price: 0,
    currency: 'TWD',
    pickupStartAt: now.add(const Duration(minutes: 1)),
    pickupEndAt: now.add(const Duration(hours: 1)),
    expiresAt: now.add(const Duration(hours: 2)),
    visibility: ListingVisibility.minimal,
    disclaimerAccepted: true,
  );

  test(
    'expiry prevents cancellation and pickup without restoring stock',
    () async {
      var clock = now;
      final repository = InMemorySurplusRepository(now: () => clock);
      final created = await repository.createListing(input(2));
      final reservation = await repository.reserveListing(
        listingId: created.listingId,
        claimerUid: 'alice',
        qty: 1,
        disclaimerAccepted: true,
      );
      clock = input(2).expiresAt;
      await expectLater(
        repository.cancelReservation(
          reservationId: reservation.id,
          claimerUid: 'alice',
        ),
        throwsA(isA<ValidationException>()),
      );
      await expectLater(
        repository.confirmPickup(
          listingId: created.listingId,
          reservationId: reservation.id,
          token: created.editToken,
          pickupCode: reservation.pickupCode,
        ),
        throwsA(isA<ValidationException>()),
      );
      await repository.refreshAvailability();
      final listing = (await repository.watchListing(created.listingId).first)!;
      expect(listing.quantityRemaining, 1);
      expect(listing.status.name, 'expired');
      expect(
        (await repository.watchReservation(reservation.id).first)?.status,
        ReservationStatus.expired,
      );
    },
  );

  test('shared inventory lifecycle contract matches demo outcomes', () async {
    final repository = InMemorySurplusRepository(now: () => now);
    final created = await repository.createListing(
      input(contract['initialTotal'] as int),
    );
    final reservations = <String, Reservation>{};
    final steps = contract['steps'] as List<dynamic>;
    for (var index = 0; index < steps.length; index++) {
      final step = steps[index] as Map<String, dynamic>;
      final actor = step['actor'] as String?;
      var ok = true;
      try {
        switch (step['op']) {
          case 'reserve':
            final reserveActor = actor!;
            reservations[reserveActor] = await repository.reserveListing(
              listingId: created.listingId,
              claimerUid: reserveActor,
              qty: step['qty'] as int,
              disclaimerAccepted: true,
            );
          case 'resize':
            await repository.updateListing(
              listingId: created.listingId,
              token: created.editToken,
              input: input(step['total'] as int),
            );
          case 'pickup':
            final reservation = reservations[actor]!;
            await repository.confirmPickup(
              listingId: created.listingId,
              reservationId: reservation.id,
              token: created.editToken,
              pickupCode: reservation.pickupCode,
            );
          case 'cancel':
            await repository.cancelReservation(
              reservationId: reservations[actor]!.id,
              claimerUid: actor!,
            );
          default:
            fail('Unexpected contract operation');
        }
      } on SurplusException {
        ok = false;
      }
      final listing = (await repository.watchListing(created.listingId).first)!;
      expect(ok, step['ok'], reason: 'step $index');
      expect(
        listing.quantityRemaining,
        step['remaining'],
        reason: 'step $index',
      );
      expect(listing.status.name, step['status'], reason: 'step $index');
      final all = await repository
          .watchReservationsForListing(
            listingId: created.listingId,
            token: created.editToken,
          )
          .first;
      final allocated = all
          .where((r) => r.status != ReservationStatus.cancelled)
          .fold<int>(0, (sum, r) => sum + r.qty);
      expect(listing.quantityRemaining + allocated, listing.quantityTotal);
    }
  });
}
