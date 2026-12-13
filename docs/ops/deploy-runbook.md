# Deployment runbook

Updated 2026-11-26. Source defaults are not proof of live configuration.

## Deployment prerequisites

- Render service: repository root (Root Directory blank), build `cd server && npm ci`, start `cd server && npm start`, health `/health`. Verify actual settings, Firebase Admin credentials, required ID tokens and allowed CORS origin.
- GitHub Pages: Actions source, API base URL if non-default, explicit compile-time repository variables.
- Firebase: correct project, deployed rules and indexes, enabled anonymous auth, dedicated email/password account for traffic administration.
- Existing `RENDER_DEPLOY_HOOK_URL` secret if using the deploy-hook workflow. Keep all private credentials out of the repository.

## Release flow

1. Review applicable CI checks and [release checklist](release-checklist.md).
2. Merge approved changes. Render deployment and Pages build are triggered by their configured workflows/auto-deploy.
3. Verify Render health, Firebase settings and actual Pages deployment revision.
4. Smoke test public map/listing, reserve/cancel/pickup, authenticated read and optional dashboard. Use a controlled test identity/listing; do not mutate real user records for a smoke test.

## Runtime configuration ownership

The seven optional traffic flags in `render.yaml` use `sync: false`: request intelligence, security probes, bot verification, frontend telemetry, GeoIP enrichment, traffic aggregation and administrator access. Render Dashboard → boxmatch-api → Environment is their source of truth. Existing Blueprint updates ignore these entries; initial Blueprint creation prompts for values. Missing variables still default to disabled in the application, and preview environments do not automatically receive these values. Required ID-token enforcement, CORS and business limits remain Blueprint-managed. See [Render Blueprint environment variables](https://render.com/docs/blueprint-spec#setting-environment-variables).

If a previous Blueprint sync reset flags to false, merging this configuration does **not** restore their previous values. First confirm that the Blueprint synced the corrected revision (use Manual Sync if auto-sync is off), then restore the intended values in the service's Environment tab and Save and deploy. Verify the live revision, health and authorized overview; check the configured flag booleans in Data quality. Confirm the values survive a subsequent Blueprint sync. Do not disclose credentials or enable optional GeoIP without local databases. The deploy-hook workflow only requests a deployment; it does not verify runtime settings or deployment completion.

## Traffic dashboard

Follow [dashboard setup](../TRAFFIC_DASHBOARD.md) and [analytics configuration](../TRAFFIC_ANALYTICS.md). Enable only the required backend flags and matching Pages variables:

| Purpose | Render | Pages variable |
|---|---|---|
| Request intelligence | `ENABLE_REQUEST_INTELLIGENCE` | — |
| Crawler verification (optional) | `ENABLE_BOT_VERIFICATION` | — |
| Website visits | `ENABLE_FRONTEND_TELEMETRY` | `BOXMATCH_ENABLE_TELEMETRY` |
| Daily aggregation | `ENABLE_TRAFFIC_AGGREGATION` | — |
| Passive security probes (optional; also requires request intelligence and aggregation) | `ENABLE_SECURITY_PROBES` | — |
| Administrator access | `ENABLE_TRAFFIC_ADMIN` | `BOXMATCH_ENABLE_TRAFFIC_ADMIN` |
| Local country/ASN (optional) | `ENABLE_GEO_ENRICHMENT` | — |

Use exact string `true` when enabling. Configure `REQUEST_IP_HMAC_SECRET` securely and only set `TRUST_PROXY_CIDRS` after verifying actual topology. No production secrets belong in frontend defines. GeoIP requires local licensed databases. Rebuild Pages after changing variables.

Create a dedicated non-anonymous account, enable Email/Password, verify authorized domains, install server dependencies and use authorized Firebase Admin credentials in a local operator terminal:

```sh
npm ci --prefix server
node scripts/manage_traffic_admin.js grant --uid YOUR_FIREBASE_UID
```

Sign in at [administrator login](https://leo0331.github.io/boxmatch/#/admin/login). Sign out/in after a claim change. Verify actual aggregates after the configured flush interval (default five minutes), and revoke only a controlled test account to exercise revocation. See the dashboard guide for revocation and safe credential handling.

## Reservation read rollout

Follow [reservation performance](reservation-loading-performance.md). After confirming deployed owner-only rules and green emulator CI, set GitHub Actions variable `BOXMATCH_DIRECT_RESERVATION_READS=true`, then rerun Pages deployment. False restores the authenticated API read path; denied Firestore reads never silently fall back. Mutations still require Express. Measure cold/warm navigation, refresh, cancellation and Firebase reads.

## Rollback

- Optional frontend/backend features: disable the affected flags and rebuild/redeploy as applicable. Keep authentication and security rules intact.
- Reservation reads: set the direct-read variable false and rebuild.
- Revert an offending application change via reviewed PR and verify deployment/health. If rolling back to a legacy listing writer or importing legacy data, stop affected writers/backend and run the forced privacy migration before restarting the current version; see [migration instructions](reservation-loading-performance.md).
- Inspect build/start logs, Firebase project/IAM configuration and rule deployment if health or authorization fails. Never log private tokens, credentials or pickup codes to diagnose an incident.

## Ongoing checks

Confirm aggregation coverage, actual proxy trust, memory and Firestore quotas, Render cold starts, authorization and map compatibility. No active crawler blocking is planned for the reviewed scope.


For the optional probe module, see [activation, privacy limits and rollback](../SECURITY_PROBE_INTELLIGENCE.md). Keep the flag false until reviewed deployment and acceptance; the existing administrator UI automatically consumes optional probe data after both components are deployed.

## Recovering failed release workflows

If the shared browser verification fails during Playwright's Ubuntu package installation (for example, a transient HTTP 403 from a runner package feed), retry the failed jobs on the current main revision. Chromium installation has a bounded three-attempt retry and still fails closed if dependencies cannot be installed; do not disable browser verification or bypass package signature checks.

For a cascading Pages failure at the exact-backend-revision gate, restore the Render deployment first and confirm that its exact-revision health check passes. Retry the failed Pages deployment jobs for the same current main revision. If the uploaded Pages artifact is missing or expired, rerun the Pages build job and its dependent deployment and smoke jobs instead. Never deploy a stale artifact or bypass revision/digest checks. A newer main revision requires its own release workflows, not a retry of the superseded release.
