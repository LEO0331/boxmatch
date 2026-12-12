const fs = require('node:fs');
const vm = require('node:vm');
const { checkInventory, checkLifecycle } = require('./inventory-properties');

function mutate(moduleName, before, after, check) {
  const source = fs.readFileSync(require.resolve('../domain/' + moduleName), 'utf8');
  expect(source.includes(before)).toBe(true);
  check(require('../domain/' + moduleName));
  const module = { exports: {} };
  vm.runInNewContext(
    source.replace(before, () => after),
    { module, exports: module.exports, Date }
  );
  expect(() => check(module.exports)).toThrow();
}
test('property suite kills overbooking mutant', () => {
  mutate('inventory', 'qty > stock.quantityRemaining', 'false', checkInventory);
});
test('property suite kills cancellation overflow mutant', () => {
  mutate(
    'inventory',
    'qty > stock.quantityTotal - stock.quantityRemaining',
    'false',
    checkInventory
  );
});
test('lifecycle suite kills premature completion mutant', () => {
  mutate('lifecycle', 'hasUnfulfilled === false', 'hasUnfulfilled !== false', checkLifecycle);
});
