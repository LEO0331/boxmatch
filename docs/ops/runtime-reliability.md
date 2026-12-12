# PR C — Runtime reliability

## Reservation recovery

The client persists one unresolved key per hashed recipient/listing scope in SharedPreferences, with a request fingerprint. Same-key retries retain the original allocation; a changed quantity is rejected while unresolved. Only a validated successful response clears the key; even business rejections retain the key for explicit retry, preventing accidental duplicate allocation after an ambiguous response. The detail page allows retry even after stock is exhausted. The server reads the current reservation (including cancellation/expiry) on replay, compares the original request fingerprint, and rejects mismatches. Existing cached outcome documents remain readable. New outcome records no longer duplicate pickup codes. Do not TTL-delete successful keys without a tombstone/age protocol: deletion could recreate an allocation. Retention remains unbounded for now. Clearing browser data, separate devices or concurrent tabs can lose/separate identities; the per-repository in-flight guard is not a cross-tab lock. Legacy unauthenticated clients remain subject to existing compatibility policy. Listing creation and token rotation are not made replay-safe by this change.

Pickup replay checks the current edit token, listing membership and exact pickup code, including completed reservations, before returning success without mutation. Wrong/revoked credentials remain rejected.

## KPI outbox

Enqueue a private event in the same transaction as listing creation, reservation or pickup. Processing atomically increments daily/global projections and deletes the pending record, optionally writing deterministic event log IDs. Immediate best-effort settlement plus bounded 25-event reconciliation at startup and every five minutes while Render is running. Cold-start recovery works without an always-on worker. No replay increments historical metrics lacking outbox records. Failures produce only structured event names. The free-tier service can sleep; delayed metrics are expected until the next start. Poison events require operator investigation. No automatic historical backfill, production migration or queue TTL.

## Reads and startup

Public browse reads at most 100 upcoming listings ordered by expiry using the existing status/expiresAt index (including legacy completed rows that may have stock). Exact listing links still work. It is an earliest-expiry window, not full pagination; completed rows may reduce the visible count. Re-subscription updates the time predicate. Recipient admission reads are capped at the configured daily limit. Other admin/recipient history queries are unchanged. Production Firebase initialization failure displays an unavailable screen rather than silently simulating transactions. Debug fallback remains.

## Verification

Deterministic before/after-commit fault hooks are test-only and cannot be invoked over HTTP. Runtime tests verify rollback, lost-response recovery and exactly-once KPI settlement. Exhaustive small-domain property tests, three targeted mutation checks and bounded executable state exploration are mandatory Jest tests. They are not a proof of all distributed executions. The focused runtime-contracts job runs independently of the full mandatory Jest suite for faster diagnostics. Existing real Auth/Firestore emulator suite is retained. Release budget defaults: raw 100 MiB, summed per-file gzip estimate 30 MiB, main JS 10 MiB; provisional until measured. CI generates manifest of file sizes and SHA-256 hashes and verifies live manifest digest + three critical files independently. Backend health reports Render's RENDER_GIT_COMMIT. Pages waits for the same backend revision; Render now deploys on every main push to satisfy revision parity. Production smoke is read-only, does not prove database health, and does not download every asset.

## Operator checklist

Before merge, confirm latest CI, disable Render dashboard auto-deploy, confirm PR B reservations listingId/status index and public listing status/expiresAt index, and reservations claimerUid/createdAt index are deployed and ready, deploy rules, verify RENDER_GIT_COMMIT availability and correct BOXMATCH_API_BASE_URL. Automatic deployment is still subject to operator settings and races with newer pushes; smoke fails on mismatch, does not roll back. Main-only deployment gates are retained. No live production configuration changed by this PR.
