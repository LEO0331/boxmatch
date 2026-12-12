const { checkInventory, checkLifecycle } = require('./inventory-properties');
test('exhaustive small inventory quantities and invalid integer edges', () => {
  checkInventory(require('../domain/inventory'));
});
test('lifecycle state and deadline cross product', () => {
  checkLifecycle(require('../domain/lifecycle'));
});
