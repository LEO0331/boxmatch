/** @param {unknown} value */
function expiryMillis(value) {
  // Native Date values may originate in a different JavaScript realm (Jest's
  // structuredClone, for example). Use the native brand check, not instanceof.
  if (value && Object.prototype.toString.call(value) === '[object Date]') {
    return Date.prototype.getTime.call(value);
  }
  if (typeof value === 'string' || typeof value === 'number') return new Date(value).getTime();
  if (
    value &&
    typeof value === 'object' &&
    'toDate' in value &&
    typeof value.toDate === 'function'
  ) {
    const date = value.toDate();
    return date && Object.prototype.toString.call(date) === '[object Date]'
      ? Date.prototype.getTime.call(date)
      : NaN;
  }
  return NaN;
}
/** @param {unknown} value @param {Date} now */
function isExpired(value, now) {
  const millis = expiryMillis(value);
  return !Number.isFinite(millis) || millis <= now.getTime();
}
/**
 * @param {{currentStatus: unknown, expiresAt: unknown, quantityRemaining: number, hasUnfulfilled?: boolean}} input
 * @param {Date} [now]
 */
function resolveListingStatus(input, now = new Date()) {
  const { currentStatus, expiresAt, quantityRemaining, hasUnfulfilled } = input;
  if (!['active', 'reserved', 'expired', 'completed'].includes(String(currentStatus)))
    return 'expired';
  if (!Number.isSafeInteger(quantityRemaining) || quantityRemaining < 0) return 'expired';
  if (
    quantityRemaining === 0 &&
    (hasUnfulfilled === false || (hasUnfulfilled === undefined && currentStatus === 'completed'))
  )
    return 'completed';
  if (currentStatus === 'expired' || isExpired(expiresAt, now)) return 'expired';
  return quantityRemaining === 0 ? 'reserved' : 'active';
}
/** @param {unknown} status @param {unknown} expiresAt @param {Date} [now] */
function resolveReservationStatus(status, expiresAt, now = new Date()) {
  if (status === 'completed' || status === 'cancelled' || status === 'expired') return status;
  return status === 'reserved' && !isExpired(expiresAt, now) ? 'reserved' : 'expired';
}

module.exports = { expiryMillis, isExpired, resolveListingStatus, resolveReservationStatus };
