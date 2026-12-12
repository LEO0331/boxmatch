/** @typedef {{quantityTotal: number, quantityRemaining: number}} Inventory */
/** @param {number} value */
function positiveQuantity(value) {
  return Number.isSafeInteger(value) && value > 0;
}
/** @param {Inventory} stock */
function validInventory(stock) {
  return (
    positiveQuantity(stock.quantityTotal) &&
    Number.isSafeInteger(stock.quantityRemaining) &&
    stock.quantityRemaining >= 0 &&
    stock.quantityRemaining <= stock.quantityTotal
  );
}
/** @param {Inventory} stock @param {number} qty */
function allocate(stock, qty) {
  if (!validInventory(stock) || !positiveQuantity(qty) || qty > stock.quantityRemaining)
    return null;
  return stock.quantityRemaining - qty;
}
/** @param {Inventory} stock @param {number} qty */
function release(stock, qty) {
  if (
    !validInventory(stock) ||
    !positiveQuantity(qty) ||
    qty > stock.quantityTotal - stock.quantityRemaining
  )
    return null;
  return stock.quantityRemaining + qty;
}
/** @param {Inventory} stock @param {number} total */
function resize(stock, total) {
  if (!validInventory(stock) || !positiveQuantity(total)) return null;
  const allocated = stock.quantityTotal - stock.quantityRemaining;
  return total < allocated ? null : total - allocated;
}

module.exports = { positiveQuantity, validInventory, allocate, release, resize };
