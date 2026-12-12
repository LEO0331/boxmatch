# Engineering guardrails (PR A)

Baseline: main 3417052, 569 Jest tests and 88.23% Flutter line coverage on 2026-12-07.

## Verification

Fast local entry point: `bash tools/quality/verify.sh` (full local checks; CI separately runs browser and emulator suites). The individual steps are:
```sh
npm ci --prefix server
npm ci --prefix tools/quality --ignore-scripts --no-audit --no-fund
(cd server && npm run lint && ../tools/quality/node_modules/.bin/tsc -p tsconfig.check.json)
tools/quality/node_modules/.bin/eslint --config tools/quality/eslint.config.cjs server scripts tools/quality tools/firestore tools/e2e
node tools/quality/architecture.cjs
node tools/quality/format.cjs js
flutter pub get --enforce-lockfile
node tools/quality/format.cjs dart
flutter analyze --no-pub
flutter test --no-pub --coverage
(cd server && npm test)
```

The formatter grandfather list contains exact original Git blob hashes, not path exclusions: any changed source must be formatted. Do not refresh baseline hashes. The initial type-check scope is observability/config.js; expand as modules are extracted. The dependency guard uses Babel AST for CommonJS/ES imports, checks circular dependencies and unreachable production modules; the Dart domain rule is a directive-level check. These are scoped safeguards, not complete unused-export or whole-program analysis.

The Firestore workflow runs rules and API transactions on an isolated demo emulator. No production credentials are needed. The browser matrix retains both feature flag configurations.

## Release operations

All automatic Pages and Render deployments call the shared verification workflow. Render blueprint autoDeploy is disabled; the operator must verify that Render dashboard auto-deploy is actually off, since changing the repository does not prove a live blueprint sync. The hook follows main, so an explicit head check rejects a superseded run, but it cannot bind a remote deployment atomically to an exact commit. Exact revision smoke checks are PR C scope. No live settings were changed by this PR.

Existing workflow/job names remain for standalone checks. Review branch protection and require Backend CI, Flutter CI, Firestore Rules CI and the browser matrix where relevant. The full release gate always runs all four suites. Review generated-artifact removal separately if historical logs contain secrets; deletion from the tree does not rewrite history.
