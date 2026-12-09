#!/usr/bin/env bash
# In-container logic for the E2E steps. Mirrors .github/workflows/e2e-tests.yml:
# install (its postinstall installs Playwright's Chromium), set up the database,
# build and start Linkwarden, then run the suite's Playwright tests.
#
# SUITE is e2e-web, e2e-email or e2e-extension. The GitHub workflow splits each
# suite into a matrix of "areas" (one job each); here we run one job per suite
# and loop over every area it lists in AREAS, so the whole suite still runs.
set -euo pipefail

corepack enable
git config --global --add safe.directory /workdir

yarn install --immutable
yarn prisma:generate
yarn prisma:deploy
yarn web:build

mkdir -p logs

if [ "$SUITE" = "e2e-email" ]; then
  echo "--- Start the mail sink and OpenID Connect provider"
  mkdir -p /tmp/mail
  node apps/web/e2e/support/mail-sink.mjs 2525 /tmp/mail > logs/mail-sink.log 2>&1 &
  node apps/web/e2e/support/oidc-provider.mjs 3999 > logs/oidc-provider.log 2>&1 &
  export E2E_MAIL_DIR=/tmp/mail
  export E2E_OIDC_URL=http://127.0.0.1:3999
  export EMAIL_FROM=e2e@lab.test
  export EMAIL_SERVER=smtp://127.0.0.1:2525
  export NEXT_PUBLIC_EMAIL_PROVIDER=true
  export NEXT_PUBLIC_OIDC_ENABLED=true
  export OIDC_CLIENT_ID=linkwarden-e2e
  export OIDC_CLIENT_SECRET=linkwarden-e2e-secret
  export OIDC_WELLKNOWN_URL=http://127.0.0.1:3999/.well-known/openid-configuration
fi

echo "--- Start Linkwarden"
yarn web:start > logs/server.log 2>&1 &
up=""
for _ in $(seq 1 60); do
  if curl -sf -o /dev/null "$E2E_BASE_URL/api/v1/config"; then
    up=1
    break
  fi
  sleep 1
done
if [ -z "$up" ]; then
  echo "Linkwarden didn't respond within 60 seconds:"
  cat logs/server.log || true
  exit 1
fi
echo "Linkwarden is up"

case "$SUITE" in
  e2e-web) e2e=(yarn workspace @linkwarden/web playwright test) ;;
  e2e-email) e2e=(yarn workspace @linkwarden/web playwright test --project="chromium email") ;;
  e2e-extension) e2e=(yarn workspace @linkwarden/extension e2e) ;;
  *) echo "Unknown suite: $SUITE"; exit 1 ;;
esac

# Run every area the suite lists in AREAS (the GitHub matrix runs one per job).
mapfile -t areas < <(node -e 'JSON.parse(process.env.AREAS).forEach(a => console.log(a))')
status=0
for area in "${areas[@]}"; do
  echo "+++ :playwright: $SUITE — $area"
  if ! node .github/scripts/test-areas.mjs "$SUITE" "$area" -- "${e2e[@]}" --reporter=list; then
    echo "^^^ +++"
    echo "Area failed: $area"
    status=1
  fi
done
exit $status
