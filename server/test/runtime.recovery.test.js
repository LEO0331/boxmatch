jest.mock('firebase-admin', () => require('./firebaseAdminMock'));
const request = require('supertest');
const admin = require('firebase-admin');
const { app, __test } = require('../index');
const auth = (call) => call.set('Authorization', 'Bearer ' + 'valid:recovery-owner');
const reserve = (id, qty = 1) =>
  auth(request(app).post('/recipient/listings/' + id + '/reserve')).send({
    qty,
    disclaimerAccepted: true,
    idempotencyKey: 'recovery-attempt'
  });
async function create() {
  const now = Date.now();
  const result = await request(app)
    .post('/enterprise/listings/create')
    .send({
      data: {
        venueId: 'venue-1',
        pickupPointText: 'Booth A',
        itemType: 'Lunchbox',
        description: 'Runtime recovery fixture',
        quantityTotal: 2,
        pickupStartAt: new Date(now + 60000).toISOString(),
        pickupEndAt: new Date(now + 3600000).toISOString(),
        expiresAt: new Date(now + 7200000).toISOString(),
        visibility: 'minimal'
      }
    });
  expect(result.status).toBe(200);
  return result.body;
}
const stock = (id) => admin.__dump('listings').find((row) => row.id === id).data.quantityRemaining;
beforeEach(() => {
  admin.__reset();
  __test.resetRequestLimits();
  __test.setBusinessFault(null);
});
afterEach(() => __test.setBusinessFault(null));

test('reserve rollback and lost response preserve one allocation and recover current outcome', async () => {
  const { listingId } = await create();
  __test.setBusinessFault((op, phase) => {
    if (op === 'reserve' && phase === 'beforeCommit') throw new Error('fixture rollback');
  });
  expect((await reserve(listingId)).status).toBe(500);
  expect(stock(listingId)).toBe(2);
  expect(admin.__dump('reservations')).toHaveLength(0);
  __test.setBusinessFault((op, phase) => {
    if (op === 'reserve' && phase === 'afterCommit') throw new Error('fixture lost response');
  });
  expect((await reserve(listingId)).status).toBe(500);
  expect(stock(listingId)).toBe(1);
  __test.setBusinessFault(null);
  const replay = await reserve(listingId);
  expect(replay.status).toBe(200);
  expect(replay.body.idempotentReplay).toBe(true);
  expect((await reserve(listingId, 2)).body.code).toBe('IDEMPOTENCY_KEY_CONFLICT');
  const reservation = replay.body.reservation;
  expect(
    (
      await auth(request(app).post('/recipient/reservations/' + reservation.id + '/cancel')).send(
        {}
      )
    ).status
  ).toBe(200);
  const cancelled = await reserve(listingId);
  expect(cancelled.body.reservation.status).toBe('cancelled');
  expect(admin.__dump('reservations')).toHaveLength(1);
  expect(stock(listingId)).toBe(2);
  await __test.reconcileKpi();
  await __test.reconcileKpi();
  expect(admin.__dump('kpi_summary')[0].data.reservation_created_count).toBe(1);
});

test('pickup replay requires current edit credential and matching code; metrics recover once', async () => {
  const created = await create();
  const reservation = (await reserve(created.listingId)).body.reservation;
  const confirm = (token, pickupCode) =>
    request(app)
      .post('/enterprise/listings/' + created.listingId + '/confirm-pickup')
      .send({ token, reservationId: reservation.id, pickupCode });
  __test.setBusinessFault((op, phase) => {
    if (op === 'pickup' && phase === 'afterCommit') throw new Error('fixture response lost');
  });
  expect((await confirm(created.token, reservation.pickupCode)).status).toBe(500);
  __test.setBusinessFault(null);
  expect((await confirm(created.token, 'wrong')).status).toBe(400);
  expect((await confirm('invalid', reservation.pickupCode)).status).toBe(403);
  const replay = await confirm(created.token, reservation.pickupCode);
  expect(replay.status).toBe(200);
  expect(replay.body.idempotentReplay).toBe(true);
  await __test.reconcileKpi();
  await __test.reconcileKpi();
  expect(admin.__dump('kpi_summary')[0].data.pickup_confirmed_count).toBe(1);
  expect(admin.__dump('kpi_outbox')).toHaveLength(0);
});
