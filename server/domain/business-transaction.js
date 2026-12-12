// Fault injection is reachable only through a test-only function, never HTTP or env.
let fault = null;
function setBusinessFault(callback) {
  if (process.env.NODE_ENV !== 'test') throw new Error('Test-only fault injection');
  fault = callback;
}
async function businessTransaction(db, operation, body) {
  const result = await db.runTransaction(async (tx) => {
    const outcome = await body(tx);
    if (fault) await fault(operation, 'beforeCommit');
    return outcome;
  });
  if (fault) await fault(operation, 'afterCommit');
  return result;
}
module.exports = { businessTransaction, setBusinessFault };
