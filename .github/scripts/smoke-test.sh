#!/usr/bin/env bash
# Runs the built API and frontend images together against real Postgres, Redis
# and RabbitMQ: migrates and seeds the demo studio, books an appointment and
# confirms its deposit, signs in as the owner and finds it, has the queue
# worker send its reminder, then checks every container shuts down cleanly.
#
# usage: smoke-test.sh <api-image> <frontend-image>
#
# Run from the repository root. Needs only Docker, with ports 3000 and 8080
# free. Payments use the built-in fake gateway: Stripe is never contacted. The
# containers are removed on exit, after their logs are printed.
set -euo pipefail

api="${1:?api image}"
frontend="${2:?frontend image}"
network=bookslot-smoke
api_url=http://localhost:8080
origin=http://localhost:3000
jar="$(mktemp)"

# Database and broker passwords are local-only values, as in docker-compose.yml.
api_env=(
  -e APP_NAME=bookslot -e "APP_URL=$api_url"
  -e "APP_KEY=base64:$(head -c 32 /dev/urandom | base64)" # throwaway, new on every run
  -e "FRONTEND_URLS=$origin" -e SANCTUM_STATEFUL_DOMAINS=localhost:3000
  -e DB_CONNECTION=pgsql -e DB_HOST=postgres -e DB_DATABASE=bookslot
  -e DB_USERNAME=bookslot_app -e DB_PASSWORD=bookslot_app_local_only
  -e REDIS_HOST=redis -e SESSION_DRIVER=redis -e CACHE_STORE=redis
  -e QUEUE_CONNECTION=rabbitmq -e RABBITMQ_HOST=rabbitmq
  -e RABBITMQ_USER=bookslot -e RABBITMQ_PASSWORD=bookslot_local_only
  -e MAIL_MAILER=log
)
migrator_env=(
  -e DB_MIGRATOR_HOST=postgres -e DB_MIGRATOR_DATABASE=bookslot
  -e DB_MIGRATOR_USERNAME=bookslot_migrator
  -e DB_MIGRATOR_PASSWORD=bookslot_migrator_local_only
)

containers=(bookslot-smoke-api bookslot-smoke-worker bookslot-smoke-frontend)

cleanup() {
  for c in bookslot-smoke-db bookslot-smoke-redis bookslot-smoke-rabbitmq "${containers[@]}"; do
    echo "--- $c logs"
    docker logs "$c" 2>&1 || true
  done
  docker rm -fv "${containers[@]}" bookslot-smoke-db bookslot-smoke-redis \
    bookslot-smoke-rabbitmq >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  rm -f "$jar"
}
trap cleanup EXIT

fail() {
  echo "::error::$1"
  exit 1
}

# wait_for <command...>: retries for up to two minutes.
wait_for() {
  for _ in $(seq 1 60); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 2
  done
  return 1
}

docker network create "$network" >/dev/null
docker run -d --name bookslot-smoke-db --network "$network" --network-alias postgres \
  -e POSTGRES_PASSWORD=postgres_superuser_local_only \
  -v "$PWD/docker/postgres/init:/docker-entrypoint-initdb.d:ro" \
  mirror.gcr.io/library/postgres:17 >/dev/null
docker run -d --name bookslot-smoke-redis --network "$network" --network-alias redis \
  mirror.gcr.io/library/redis:7-alpine >/dev/null
docker run -d --name bookslot-smoke-rabbitmq --network "$network" --network-alias rabbitmq \
  -e RABBITMQ_DEFAULT_USER=bookslot -e RABBITMQ_DEFAULT_PASS=bookslot_local_only \
  mirror.gcr.io/library/rabbitmq:4-management-alpine >/dev/null
# -h forces TCP, which opens only after the init scripts have run.
wait_for docker exec bookslot-smoke-db pg_isready -q -h 127.0.0.1 -U postgres ||
  fail "PostgreSQL never became ready"
# As the broker's own user: run as root while it is still starting, the check
# creates an Erlang cookie the broker cannot read, and the broker exits.
wait_for docker exec --user rabbitmq bookslot-smoke-rabbitmq rabbitmq-diagnostics -q check_port_connectivity ||
  fail "RabbitMQ never became ready"

docker run --rm --network "$network" "${api_env[@]}" "${migrator_env[@]}" \
  "$api" php artisan migrate --database=pgsql_migrator --force
# The demo seeder refuses to run outside local or testing.
docker run --rm --network "$network" "${api_env[@]}" "${migrator_env[@]}" -e APP_ENV=testing \
  "$api" php artisan db:seed --database=pgsql_migrator --force

docker run -d --name bookslot-smoke-api --network "$network" -p 8080:8080 \
  "${api_env[@]}" "$api" >/dev/null
# The image stops Apache with SIGWINCH; the worker exits on SIGTERM.
docker run -d --name bookslot-smoke-worker --network "$network" --stop-signal SIGTERM \
  "${api_env[@]}" "$api" php artisan queue:work --tries=3 >/dev/null
# The API address is set at run time, as a deployment would.
docker run -d --name bookslot-smoke-frontend --network "$network" -p 3000:3000 \
  -e "NUXT_PUBLIC_API_ORIGIN=$api_url" -e "NUXT_PUBLIC_API_BASE=$api_url/api" \
  "$frontend" >/dev/null
wait_for curl -fsS "$api_url/up" || fail "the API never became ready"
wait_for curl -fsS "$origin/tenants/demo-studio" || fail "the frontend never became ready"

page="$(curl -fsS "$origin/tenants/demo-studio")"
grep -qF "$api_url/api" <<<"$page" || fail "the frontend did not pick up the API address"

# call <curl arguments...>: a request from the frontend's origin, with cookies
# and, once there is one, the CSRF token.
call() {
  local token
  token="$(awk '$6 == "XSRF-TOKEN" { print $7 }' "$jar")"
  curl -sS -b "$jar" -c "$jar" -H "Origin: $origin" -H 'Accept: application/json' \
    -H 'Content-Type: application/json' -H "X-XSRF-TOKEN: ${token//%3D/=}" "$@"
}
psql_value() {
  docker exec bookslot-smoke-db psql -U postgres -d bookslot -tAc "$1"
}

headers="$(call -D - -o /dev/null "$api_url/sanctum/csrf-cookie")"
grep -qi "^access-control-allow-origin: $origin" <<<"$headers" ||
  fail "the API did not allow the frontend's origin: $headers"

# A customer books the first free slot and confirms the deposit.
tenant="$api_url/api/tenants/demo-studio"
service="$(call -f "$tenant/services" | jq -r '.services[0].id')"
version="$(call -f "$tenant/services/$service/mandate" | jq -r .template_version)"
slot="$(call -f "$tenant/availability?service_id=$service&from=$(date -u -d '+2 days' +%F)&to=$(date -u -d '+9 days' +%F)" |
  jq -c '.slots[0]')"
booking="$(jq -n --arg service "$service" --arg version "$version" --argjson slot "$slot" \
  '{service_id: $service, staff_id: $slot.staff_id, starts_at: $slot.starts_at,
    customer: {name: "Smoke Test", email: "smoke@example.com"},
    mandate_accepted: true, mandate_template_version: $version}')"
created="$(call --data "$booking" "$tenant/bookings")"
appointment="$(jq -r '.appointment_id // empty' <<<"$created")"
[ -n "$appointment" ] || fail "the booking was refused: $created"
confirmed="$(call --data '{}' "$api_url/api/bookings/$(jq -r .payment_confirmation_token <<<"$created")/confirm-payment")"
[ "$(jq -r .status <<<"$confirmed")" = confirmed ] || fail "the deposit was not confirmed: $confirmed"

# The owner signs in and finds the appointment.
code="$(call -o /dev/null -w '%{http_code}' "$api_url/api/owner/appointments")"
[ "$code" = 401 ] || fail "the owner's appointments answered $code without a login"
code="$(call -o /dev/null -w '%{http_code}' "$tenant/login" \
  --data '{"email":"owner@demo-studio.test","password":"wrong-password"}')"
[ "$code" = 401 ] || fail "a wrong password got $code"
code="$(call -o /dev/null -w '%{http_code}' "$tenant/login" \
  --data '{"email":"owner@demo-studio.test","password":"password"}')"
[ "$code" = 200 ] || fail "the owner's login got $code"
listed="$(call "$api_url/api/owner/appointments")"
grep -qF "$appointment" <<<"$listed" || fail "the owner did not see the booking: $listed"
echo "booked, confirmed the deposit and found it as the owner"

# Move the appointment to two hours from now, so its reminder is due, and let
# the worker send it through RabbitMQ.
psql_value "UPDATE appointments SET appointment_range =
  tstzrange(now() + interval '125 minutes', now() + interval '185 minutes', '[)')
  WHERE id = '$appointment'" >/dev/null
docker exec -e HOME=/tmp bookslot-smoke-api php artisan reminders:dispatch
reminder_sent() {
  [ "$(psql_value "SELECT status FROM notification_deliveries
    WHERE appointment_id = '$appointment'")" = sent ]
}
wait_for reminder_sent || fail "the worker did not send the reminder"
echo "the queue worker sent the reminder"

# A studio created the way a production deployment would, with no seeder.
studio_password="$(head -c 24 /dev/urandom | base64)" # throwaway
docker run --rm --network "$network" "${api_env[@]}" -e APP_ENV=production \
  -e "STUDIO_OWNER_PASSWORD=$studio_password" \
  "$api" php artisan studio:create "Smoke Studio" smoke-studio owner@smoke-studio.test --no-interaction ||
  fail "studio:create failed"
jar_demo="$jar"
jar="$(mktemp)"
call -o /dev/null "$api_url/sanctum/csrf-cookie"
code="$(call -o /dev/null -w '%{http_code}' "$api_url/api/tenants/smoke-studio/login" \
  --data "$(jq -n --arg p "$studio_password" '{email: "owner@smoke-studio.test", password: $p}')")"
[ "$code" = 200 ] || fail "the new studio's owner got $code signing in"
listed="$(call -f "$api_url/api/owner/appointments")"
grep -qF "$appointment" <<<"$listed" && fail "the new studio sees the demo studio's booking"
rm -f "$jar"
jar="$jar_demo"
echo "created a studio and signed in as its owner"

[ "$(docker inspect -f '{{.State.Running}}' bookslot-smoke-worker)" = true ] ||
  fail "the queue worker stopped"

for c in "${containers[@]}"; do
  docker stop --time 30 "$c" >/dev/null
  exit_code=$(docker inspect -f '{{.State.ExitCode}}' "$c")
  [ "$exit_code" = 0 ] || fail "$c exited with code $exit_code on shutdown"
done
