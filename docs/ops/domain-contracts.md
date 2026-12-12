# PR B — Inventory, reservation and privacy contracts

## Canonical rules

- Quantities are safe integers; total and reservation quantity must be positive; remaining is between zero and total. Allocated stock = total - remaining, including collected and expired allocations. A cancellation restores quantity once; a stock resize cannot go below allocation.
- A zero-remaining listing is reserved while any reservation remains unfulfilled. It is completed only after all allocated units have been collected. Before expiry, cancellation or an explicit stock increase can reopen stock. Older completed listings with positive stock are derived as available if not expired.
- Reservation states: reserved -> cancelled, completed or expired. Terminal states cannot transition backwards; duplicate cancellation is success without a second stock change. Pickup response recovery remains PR C.
- Expiry is a hard deadline at <= current time; expired reservations cannot be picked up or cancelled. Expiry does not return food to inventory. A listing deadline cannot change after any outstanding or consumed allocation; a new listing is the explicit way to offer additional food after expiry with allocations. A listing without allocations may renew its deadline.
- The server owns all mutations; reads project expiry without writing to Firestore. No scheduled expiry materialization or production backfill is introduced here. Stored status may lag effective status. Direct Firestore readers must derive expiration; the backend API returns effective reservation status. Legacy completed records with unfulfilled allocations are repaired on authorized pickup/cancellation/stock changes, not bulk rewritten.
- Public Listing model contains no private credential metadata; demo credentials are held in a separate private map. Firestore rules unchanged. Legacy client seed and expiry writes removed; venue seed fallback remains read-only.
- Demo/API contract fixture: contracts/inventory-lifecycle.json; API Jest test and Flutter demo test assert the same outcomes and inventory conservation. Auth, admission limits, HTTP replay and infrastructure behavior remain intentionally distinct. Real emulator tests cover contention and completion.

## Rollout

Deploy the added reservations listingId/status index and wait until ready before rolling out the backend, then release the frontend. Existing API paths and response shapes are preserved; invalid quantities and expired operations now fail closed. No live schema migration, credentials or configuration changed by this PR. The bounded unfulfilled query reads at most two reservation documents on final pickup, one on zero-remaining resize. Emulator verification does not establish production index readiness.

The domain modules are pure and strictly type-checked. HTTP transaction orchestration remains in index.js; PR C handles operation identity, durable outcome recovery, KPI reconciliation and read budgets. Historical malformed records may require operator remediation rather than automatic repair.
