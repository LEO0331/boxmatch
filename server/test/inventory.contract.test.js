jest.mock('firebase-admin', () => require('./firebaseAdminMock'));
const request = require('supertest');
const admin = require('firebase-admin');
const { app, __test } = require('../index');
const contract = require('../../contracts/inventory-lifecycle.json');

const listing = (id) => admin.__dump('listings').find((entry) => entry.id === id).data;
function payload(total) {
  const now = Date.now();
  return {
    venueId: 'venue-1',
    pickupPointText: 'Booth A',
    itemType: 'Lunchbox',
    description: 'Shared inventory contract',
    quantityTotal: total,
    pickupStartAt: new Date(now + 60000).toISOString(),
    pickupEndAt: new Date(now + 3600000).toISOString(),
    expiresAt: new Date(now + 7200000).toISOString(),
    visibility: 'minimal'
  };
}
async function create(total) {
  const result = await request(app)
    .post('/enterprise/listings/create')
    .send({ data: payload(total) });
  expect(result.status).toBe(200);
  return result.body;
}
function reserve(id, actor, qty, key) {
  return request(app)
    .post('/recipient/listings/' + id + '/reserve')
    .set('Authorization', 'Bearer ' + 'valid:' + actor)
    .send({ qty, disclaimerAccepted: true, idempotencyKey: key });
}
function cancel(reservationId, actor) {
  return request(app)
    .post('/recipient/reservations/' + reservationId + '/cancel')
    .set('Authorization', 'Bearer ' + 'valid:' + actor)
    .send({});
}
function pickup(created, reservation) {
  return request(app)
    .post('/enterprise/listings/' + created.listingId + '/confirm-pickup')
    .send({
      token: created.token,
      reservationId: reservation.id,
      pickupCode: reservation.pickupCode
    });
}
beforeEach(() => {
  admin.__reset();
  __test.resetRequestLimits();
});
test('shared inventory lifecycle contract matches API outcomes and stored quantities', async () => {
  const created = await create(contract.initialTotal);
  const id = created.listingId;
  const reservations = new Map();
  for (const [index, step] of contract.steps.entries()) {
    let result;
    if (step.op === 'reserve') {
      result = await reserve(id, step.actor, step.qty, 'step-' + index);
      if (result.status === 200) reservations.set(step.actor, result.body.reservation);
    } else if (step.op === 'resize') {
      result = await request(app)
        .post('/enterprise/listings/' + id + '/update')
        .send({ token: created.token, data: { quantityTotal: step.total } });
    } else if (step.op === 'pickup') {
      result = await pickup(created, reservations.get(step.actor));
    } else if (step.op === 'cancel') {
      result = await cancel(reservations.get(step.actor).id, step.actor);
    } else {
      throw new Error('Unexpected contract operation');
    }
    expect({
      step: index,
      ok: result.status === 200,
      remaining: listing(id).quantityRemaining,
      status: listing(id).status
    }).toEqual({ step: index, ok: step.ok, remaining: step.remaining, status: step.status });
    const state = listing(id);
    const allocated = admin
      .__dump('reservations')
      .filter((entry) => entry.data.listingId === id && entry.data.status !== 'cancelled')
      .reduce((sum, entry) => sum + entry.data.qty, 0);
    expect(state.quantityRemaining + allocated).toBe(state.quantityTotal);
  }
});
test('expired reservation cannot be collected or cancelled; expiration does not release food', async () => {
  const created = await create(2);
  const result = await reserve(created.listingId, 'alice', 1, 'expiry');
  expect(result.status).toBe(200);
  const reservation = result.body.reservation;
  const db = admin.firestore();
  await db
    .collection('reservations')
    .doc(reservation.id)
    .update({ expiresAt: new Date(Date.now() - 1) });
  expect((await pickup(created, reservation)).status).toBe(400);
  expect((await cancel(reservation.id, 'alice')).status).toBe(400);
  expect(listing(created.listingId).quantityRemaining).toBe(1);
});
test('deadline cannot change after allocation', async () => {
  const created = await create(2);
  expect((await reserve(created.listingId, 'alice', 1, 'deadline')).status).toBe(200);
  const result = await request(app)
    .post('/enterprise/listings/' + created.listingId + '/update')
    .send({
      token: created.token,
      data: { expiresAt: new Date(Date.now() + 10800000).toISOString() }
    });
  expect(result.status).toBe(400);
});
