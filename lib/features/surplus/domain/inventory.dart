/// Validated stock values shared by public models and the demo repository.
final class Inventory {
  Inventory({required this.total, required this.remaining}) {
    if (!isPositiveQuantity(total) || remaining < 0 || remaining > total) {
      throw ArgumentError('Invalid inventory quantities.');
    }
  }

  final int total;
  final int remaining;
  int get allocated => total - remaining;

  static bool isPositiveQuantity(int value) =>
      value > 0 && value <= 9007199254740991;

  int? allocate(int qty) =>
      isPositiveQuantity(qty) && qty <= remaining ? remaining - qty : null;

  int? release(int qty) =>
      isPositiveQuantity(qty) && qty <= allocated ? remaining + qty : null;

  int? resize(int nextTotal) =>
      isPositiveQuantity(nextTotal) && nextTotal >= allocated
      ? nextTotal - allocated
      : null;
}
