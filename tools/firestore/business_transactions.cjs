const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const projectId = 'demo-boxmatch-reservations';
const host = process.env.FIRESTORE_EMULATOR_HOST;
const authHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;
assert.match(host || '', /^(127\.0\.0\.1|localhost):\d+$/);
assert.match(authHost || '', /^(127\.0\.0\.1|localhost):\d+$/);
assert.equal(process.env.GCLOUD_PROJECT, projectId);
for (const key of [
  'FIREBASE_PROJECT_ID',
  'FIREBASE_CLIENT_EMAIL',
  'FIREBASE_PRIVATE_KEY',
  'GOOGLE_APPLICATION_CREDENTIALS'
]) {
  assert.ok(!process.env[key], 'Production credentials are forbidden: ' + key);
}
process.env.REQUIRE_ID_TOKEN = 'true';
const admin = require('../../server/firebaseAdmin');
admin.initializeApp({ projectId });
const db = admin.firestore();
const request = require('../../server/node_modules/supertest');
const { app } = require('../../server/index');
let alice, bob;

async function signIn() {
  const response = await fetch(
    'http://' + authHost + '/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo-key',
    {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ returnSecureToken: true })
    }
  );
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.ok(body.idToken && body.localId);
  return { token: body.idToken, uid: body.localId };
}

before(async () => {
  const cleared = await fetch(
    'http://' + host + '/emulator/v1/projects/' + projectId + '/databases/(default)/documents',
    { method: 'DELETE' }
  );
  assert.equal(cleared.status, 200);
  [alice, bob] = await Promise.all([signIn(), signIn()]);
});
after(async () => {
  await db.terminate();
  const { getApp, deleteApp } = require('node:module').createRequire(
    require.resolve('../../server/package.json')
  )('firebase-admin/app');
  await deleteApp(getApp());
});

async function createListing(quantityTotal, includeToken = false) {
  const now = Date.now();
  const response = await request(app)
    .post('/enterprise/listings/create')
    .send({
      data: {
        venueId: 'taipei-nangang-exhibition-center-hall-1',
        pickupPointText: 'Emulator fixture',
        itemType: 'Drink',
        description: 'Isolated integration test',
        quantityTotal,
        pickupStartAt: new Date(now + 1800000).toISOString(),
        pickupEndAt: new Date(now + 5400000).toISOString(),
        expiresAt: new Date(now + 9000000).toISOString(),
        visibility: 'minimal'
      }
    });
  assert.equal(response.status, 200, JSON.stringify(response.body));
  return includeToken ? response.body : response.body.listingId;
}
function reserve(listingId, user, key) {
  return request(app)
    .post('/recipient/listings/' + listingId + '/reserve')
    .set('Authorization', 'Bearer ' + user.token)
    .send({ claimerUid: user.uid, qty: 1, disclaimerAccepted: true, idempotencyKey: key });
}
function cancel(reservationId, user) {
  return request(app)
    .post('/recipient/reservations/' + reservationId + '/cancel')
    .set('Authorization', 'Bearer ' + user.token)
    .send({ claimerUid: user.uid });
}
async function inventory(listingId) {
  const listing = (await db.collection('listings').doc(listingId).get()).data();
  const reservations = await db
    .collection('reservations')
    .where('listingId', '==', listingId)
    .get();
  return { listing, reservations: reservations.docs.map((doc) => doc.data()) };
}

test('real concurrent reservations allocate the last unit only once; owner cancellation releases it once', async () => {
  const listingId = await createListing(1);
  const results = await Promise.all([
    reserve(listingId, alice, 'last-a'),
    reserve(listingId, bob, 'last-b')
  ]);
  assert.deepEqual(results.map((result) => result.status).sort(), [200, 400]);
  const winnerIndex = results.findIndex((result) => result.status === 200);
  const winner = winnerIndex === 0 ? alice : bob;
  const other = winnerIndex === 0 ? bob : alice;
  const reservationId = results[winnerIndex].body.reservation.id;
  let state = await inventory(listingId);
  assert.equal(state.listing.quantityRemaining, 0);
  assert.equal(state.reservations.length, 1);
  assert.equal(state.reservations[0].claimerUid, winner.uid);
  assert.equal((await cancel(reservationId, other)).status, 400);
  const cancellations = await Promise.all([
    cancel(reservationId, winner),
    cancel(reservationId, winner)
  ]);
  assert.deepEqual(
    cancellations.map((result) => result.status),
    [200, 200]
  );
  state = await inventory(listingId);
  assert.equal(state.listing.quantityRemaining, 1);
  assert.equal(state.reservations[0].status, 'cancelled');
});

test('concurrent identical operation keys return one reservation and decrement stock once', async () => {
  const listingId = await createListing(2);
  const results = await Promise.all([
    reserve(listingId, alice, 'same-key'),
    reserve(listingId, alice, 'same-key')
  ]);
  assert.deepEqual(
    results.map((result) => result.status),
    [200, 200]
  );
  assert.equal(results[0].body.reservation.id, results[1].body.reservation.id);
  const state = await inventory(listingId);
  assert.equal(state.listing.quantityRemaining, 1);
  assert.equal(state.reservations.length, 1);
  assert.equal(state.reservations[0].qty, 1);
});

test('pickup followed by cancellation reopens stock without premature listing completion', async () => {
  const created = await createListing(2, true);
  const listingId = created.listingId;
  const a = await reserve(listingId, alice, 'pickup-a');
  const b = await reserve(listingId, bob, 'cancel-b');
  assert.equal(a.status, 200);
  assert.equal(b.status, 200);
  const first = a.body.reservation;
  const pickup = await request(app)
    .post('/enterprise/listings/' + listingId + '/confirm-pickup')
    .send({ token: created.token, reservationId: first.id, pickupCode: first.pickupCode });
  assert.equal(pickup.status, 200, JSON.stringify(pickup.body));
  let state = await inventory(listingId);
  assert.equal(state.listing.status, 'reserved');
  assert.equal(state.listing.quantityRemaining, 0);
  const cancellation = await cancel(b.body.reservation.id, bob);
  assert.equal(cancellation.status, 200);
  state = await inventory(listingId);
  assert.equal(state.listing.status, 'active');
  assert.equal(state.listing.quantityRemaining, 1);
  assert.equal(state.reservations.filter((r) => r.status === 'completed').length, 1);
});

test('concurrent final pickups complete a listing only once all allocations are collected', async () => {
  const created = await createListing(2, true);
  const listingId = created.listingId;
  // Separate principals keep the daily admission budgets independent of other scenarios.
  const [firstUser, secondUser] = await Promise.all([signIn(), signIn()]);
  const first = await reserve(listingId, firstUser, 'concurrent-pickup-a');
  const second = await reserve(listingId, secondUser, 'concurrent-pickup-b');
  assert.equal(first.status, 200);
  assert.equal(second.status, 200);
  const confirm = (r) =>
    request(app)
      .post('/enterprise/listings/' + listingId + '/confirm-pickup')
      .send({ token: created.token, reservationId: r.id, pickupCode: r.pickupCode });
  const results = await Promise.all([
    confirm(first.body.reservation),
    confirm(second.body.reservation)
  ]);
  assert.deepEqual(
    results.map((result) => result.status),
    [200, 200]
  );
  const state = await inventory(listingId);
  assert.equal(state.listing.status, 'completed');
  assert.equal(state.listing.quantityRemaining, 0);
  assert.equal(state.reservations.filter((r) => r.status === 'completed').length, 2);
});
