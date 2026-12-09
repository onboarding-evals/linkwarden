#!/usr/bin/env bash
# In-container logic for the Integration (Database) step. Mirrors
# .github/workflows/integration-tests.yml: generate the Prisma client, apply
# migrations, then run the *.integration.test.ts files for the area.
set -euo pipefail

corepack enable
git config --global --add safe.directory /workdir

yarn install --immutable
yarn prisma:generate
yarn prisma:deploy

node .github/scripts/test-areas.mjs integration "$AREA" -- yarn vitest run
