const { createHash } = require('node:crypto');
/** @param {string} uid @param {string} listingId @param {number} qty */
function reservationFingerprint(uid, listingId, qty) {
  return createHash('sha256')
    .update(JSON.stringify([uid, listingId, qty, true]))
    .digest('hex');
}
module.exports = { reservationFingerprint };
