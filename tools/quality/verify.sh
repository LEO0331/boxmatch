#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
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
(cd server && npm test && npm audit --omit=dev --audit-level=high)
