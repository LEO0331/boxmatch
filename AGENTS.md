# BoxMatch engineering rules

Read README.md, docs/ops/engineering-guardrails.md and the relevant security/runbook docs before modifying code.

- Keep Flutter domain independent of presentation, Firebase and transport. Business mutations belong to the authoritative Express API; public Firestore rules must not be weakened.
- Never log credentials, pickup codes, raw tokens or private identity metadata. Never place service account data in commits.
- Preserve inventory, ownership and transaction guarantees. Add regression tests before changing behavior; use the emulator for integration tests, never production.
- Keep demo and production behavior aligned except for deliberate infrastructure differences. Do not introduce silent production fallbacks.
- Run verification before requesting merge. Do not disable checks, decrease coverage or add new formatter baseline entries to make a change pass.
- Preserve the free-tier resource budget. Prefer bounded queries and retries. Coordinate backend/frontend contract rollouts.
- Do not deploy, alter production configuration or migrate production data without explicit operator approval.
- PR A establishes the guards; PR B owns domain/lifecycle changes; PR C owns retry recovery and advanced runtime verification.
