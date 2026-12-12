const { checkInventory, checkLifecycle } = require('./inventory-properties');
test('exhaustive small inventory quantities and invalid integer edges', () => {
  checkInventory(require('../domain/inventory'));
});
test('lifecycle state and deadline cross product', () => {
  checkLifecycle(require('../domain/lifecycle'));
});

test('Firestore-like cross-realm Date values preserve expiration semantics', () => {
  const vm = require('node:vm');
  const { resolveReservationStatus } = require('../domain/lifecycle');
  const deadline = vm.runInNewContext('new Date(1000)');
  expect(resolveReservationStatus('reserved', deadline, new Date(999))).toBe('reserved');
  expect(resolveReservationStatus('reserved', deadline, new Date(1000))).toBe('expired');
});
