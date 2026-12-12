const assert = require('node:assert/strict');
// Enumerate every small inventory state and quantity; exercise integer extremes too.
function checkInventory(api) {
  for (let total = 1; total <= 20; total++) {
    for (let remaining = 0; remaining <= total; remaining++) {
      const stock = { quantityTotal: total, quantityRemaining: remaining };
      for (let qty = -1; qty <= total + 1; qty++) {
        assert.equal(
          api.allocate(stock, qty),
          qty > 0 && qty <= remaining ? remaining - qty : null
        );
        assert.equal(
          api.release(stock, qty),
          qty > 0 && qty <= total - remaining ? remaining + qty : null
        );
        assert.equal(
          api.resize(stock, qty),
          qty > 0 && qty >= total - remaining ? qty - (total - remaining) : null
        );
      }
    }
  }
  for (const value of [NaN, Infinity, -1, 0, 0.5, Number.MAX_SAFE_INTEGER + 1, '1']) {
    assert.equal(api.positiveQuantity(value), false);
  }
  assert.equal(api.allocate({ quantityTotal: 1, quantityRemaining: 2 }, 1), null);
  assert.equal(api.allocate({ quantityTotal: 1, quantityRemaining: 1 }, 0), null);
}
function checkLifecycle(api) {
  const now = new Date('2026-01-01T12:00:00Z');
  const future = new Date(now.getTime() + 1);
  const past = new Date(now.getTime() - 1);
  for (const expiresAt of [past, now, future, null, 'invalid']) {
    for (const status of ['reserved', 'cancelled', 'completed', 'expired', 'unknown']) {
      const expected = ['cancelled', 'completed', 'expired'].includes(status)
        ? status
        : status === 'reserved' && expiresAt === future
          ? 'reserved'
          : 'expired';
      assert.equal(api.resolveReservationStatus(status, expiresAt, now), expected);
    }
  }
  assert.equal(
    api.resolveListingStatus(
      { currentStatus: 'reserved', expiresAt: future, quantityRemaining: 0, hasUnfulfilled: true },
      now
    ),
    'reserved'
  );
  assert.equal(
    api.resolveListingStatus(
      { currentStatus: 'reserved', expiresAt: future, quantityRemaining: 0, hasUnfulfilled: false },
      now
    ),
    'completed'
  );
  assert.equal(
    api.resolveListingStatus(
      { currentStatus: 'completed', expiresAt: future, quantityRemaining: 1 },
      now
    ),
    'active'
  );
  assert.equal(
    api.resolveListingStatus(
      { currentStatus: 'unknown', expiresAt: future, quantityRemaining: 1 },
      now
    ),
    'expired'
  );
}
module.exports = { checkInventory, checkLifecycle };
