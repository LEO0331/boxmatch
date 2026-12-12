import 'package:boxmatch/features/surplus/data/reservation_attempts.dart';
import 'package:boxmatch/features/surplus/domain/surplus_exceptions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'pending identity survives recreation and is scoped to owner and listing',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final first = ReservationAttempts(prefs);
      final key = await first.begin('owner', 'listing', 1);
      final second = ReservationAttempts(prefs);
      expect(second.pending('owner', 'listing'), isTrue);
      expect(await second.begin('owner', 'listing', 1), key);
      expect(second.pending('other', 'listing'), isFalse);
      expect(second.pending('owner', 'other'), isFalse);
      await expectLater(
        second.begin('owner', 'listing', 2),
        throwsA(isA<ValidationException>()),
      );
      expect(prefs.getKeys().single, isNot(contains('owner')));
      expect(prefs.getKeys().single, isNot(contains('listing')));
      await second.finish('owner', 'listing', 'wrong');
      expect(second.pending('owner', 'listing'), isTrue);
      await second.finish('owner', 'listing', key);
      expect(ReservationAttempts(prefs).pending('owner', 'listing'), isFalse);
      expect(
        await ReservationAttempts(prefs).begin('owner', 'listing', 1),
        isNot(key),
      );
    },
  );
}
