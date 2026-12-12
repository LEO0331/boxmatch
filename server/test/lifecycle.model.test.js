const { allocate, release, resize } = require('../domain/inventory');
const { resolveListingStatus } = require('../domain/lifecycle');
// Bounded exhaustive model: up to three stock units, two reservation slots,
// expiry, replay, pickup and cancellation. State is abstract, not a DB proof.
test('bounded state exploration preserves inventory and terminal transitions', () => {
  const now = new Date(0);
  const future = new Date(1);
  const queue = [{ total: 2, remaining: 2, slots: [0, 0], expired: false }];
  const seen = new Set();
  while (queue.length) {
    const state = queue.shift();
    const key = JSON.stringify(state);
    if (seen.has(key)) continue;
    seen.add(key);
    const { total, remaining, slots, expired } = state;
    const stock = { quantityTotal: total, quantityRemaining: remaining };
    const allocated = slots.filter((value) => [1, 2, 4].includes(value)).length;
    expect(remaining + allocated).toBe(total);
    expect(remaining).toBeGreaterThanOrEqual(0);
    const status = resolveListingStatus(
      {
        currentStatus: expired ? 'expired' : 'active',
        expiresAt: expired ? now : future,
        quantityRemaining: remaining,
        hasUnfulfilled: slots.some((value) => value === 1 || value === 4)
      },
      now
    );
    if (status === 'completed')
      expect(slots.every((value) => [0, 2, 3].includes(value))).toBe(true);
    if (expired) continue;
    queue.push({ ...state, expired: true, slots: slots.map((value) => (value === 1 ? 4 : value)) });
    for (let totalNext = 1; totalNext <= 3; totalNext++) {
      const value = resize(stock, totalNext);
      if (value !== null) queue.push({ ...state, total: totalNext, remaining: value });
    }
    for (let i = 0; i < slots.length; i++) {
      const setSlot = (value) => slots.map((current, index) => (index === i ? value : current));
      if (slots[i] === 0 && allocate(stock, 1) !== null) {
        queue.push({ ...state, remaining: allocate(stock, 1), slots: setSlot(1) });
      }
      if (slots[i] === 1) {
        queue.push({ ...state, slots: setSlot(2) });
        queue.push({ ...state, remaining: release(stock, 1), slots: setSlot(3) });
      }
      // Same logical operation replay is a self-loop.
      queue.push(state);
    }
  }
  expect(seen.size).toBeGreaterThan(30);
});
