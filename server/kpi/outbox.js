// Business transactions enqueue a durable, private event. Processing increments
// both projections and removes the event in one transaction, even under retries.
function createKpiOutbox(db, fieldValue, estimateKg, report) {
  const pending = db.collection('kpi_outbox');
  let draining = null;
  function enqueue(tx, event, now) {
    const id = event.eventType + '_' + (event.reservationId || event.listingId);
    tx.set(pending.doc(id), {
      ...event,
      dayKey: now.toISOString().slice(0, 10),
      createdAt: now
    });
    return id;
  }
  async function apply(id) {
    return db.runTransaction(async (tx) => {
      const ref = pending.doc(id);
      const snapshot = await tx.get(ref);
      if (!snapshot.exists) return false;
      const event = snapshot.data();
      const qty = event.qty;
      const estimatedKg = estimateKg(event.itemType, qty);
      const increments = {
        listing_created: { listing_created_count: 1, listed_qty_total: qty },
        reservation_created: {
          reservation_created_count: 1,
          reserved_qty_total: qty,
          estimated_meals_reserved_total: qty
        },
        pickup_confirmed: {
          pickup_confirmed_count: 1,
          pickup_qty_total: qty,
          estimated_meals_picked_up_total: qty,
          estimated_kg_diverted_total: estimatedKg
        }
      }[event.eventType];
      if (!increments || !Number.isSafeInteger(qty) || qty <= 0)
        throw new Error('Invalid KPI event');
      const patch = Object.fromEntries(
        Object.entries(increments).map(([key, value]) => [key, fieldValue.increment(value)])
      );
      const now = new Date();
      tx.set(
        db.collection('kpi_daily').doc(event.dayKey),
        { dayKey: event.dayKey, updatedAt: now, ...patch },
        { merge: true }
      );
      tx.set(
        db.collection('kpi_summary').doc('global'),
        { updatedAt: now, ...patch },
        { merge: true }
      );
      if (process.env.ENABLE_KPI_EVENT_LOGS === 'true') {
        tx.set(db.collection('kpi_events').doc(id), { ...event, estimatedMeals: qty, estimatedKg });
      }
      tx.delete(ref);
      return true;
    });
  }
  async function settle(id) {
    if (!id) return;
    try {
      await apply(id);
    } catch (_) {
      report('kpi.outbox.pending');
    }
  }
  function reconcile() {
    if (draining) return draining;
    draining = (async () => {
      const snapshot = await pending.limit(25).get();
      for (const doc of snapshot.docs) await settle(doc.id);
    })()
      .catch(() => report('kpi.outbox.scan_failed'))
      .finally(() => {
        draining = null;
      });
    return draining;
  }
  return { enqueue, settle, reconcile };
}
module.exports = { createKpiOutbox };
