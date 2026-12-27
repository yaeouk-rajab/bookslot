# bookslot

**Private commercial project — booking, deposits, and no-show protection for
appointment-based service businesses.**

> `bookslot` is a working name, not a final commitment — see
> `docs/project-memory/00-project-brief.md`.

This repository is at **Session 8 (first implementation session)**. The
Laravel API scaffold, database schema, and tenant-isolation test suite exist;
no controllers, routes, Stripe integration, or frontend do yet. See
`docs/project-memory/12-session-handoff.md` for the current state and what
the next session should build.

## Screenshots

![Public booking page](docs/screenshots/public-booking.png)

![Owner appointments list](docs/screenshots/owner-appointments.png)

![Owner services](docs/screenshots/owner-services.png)

![Owner availability](docs/screenshots/owner-availability.png)

_Real captures: a Playwright spec drives the running app against the real API with seeded demo data, run by the manual `Screenshots` workflow (`.github/workflows/screenshots.yml`). They are taken against the dev server, so the Nuxt DevTools badge shows at the bottom._

## Start here

- [`docs/project-memory/00-project-brief.md`](docs/project-memory/00-project-brief.md) —
  what this is, why it exists, and the business assumptions behind it.
- [`docs/project-memory/01-scope-and-non-goals.md`](docs/project-memory/01-scope-and-non-goals.md) —
  MVP scope, paid-expansion roadmap, and explicit non-goals.
- [`docs/project-memory/03-architecture.md`](docs/project-memory/03-architecture.md) —
  the recommended technical architecture and why.
- [`docs/project-memory/04-data-model.md`](docs/project-memory/04-data-model.md) —
  the authoritative schema this session's migrations implement.
- [`docs/project-memory/12-session-handoff.md`](docs/project-memory/12-session-handoff.md) —
  current state and what the next session should do.

## Local development

Requires PHP 8.4+, Composer, and Docker.

```bash
docker compose up -d          # Postgres 17 + Redis
cp .env.example .env
composer install
php artisan key:generate
php artisan migrate --database=pgsql_migrator --force
```

Two Postgres roles exist from the first migration onward, per D-0009/D-0020
(`docs/project-memory/09-decision-log.md`): `bookslot_app` (the only role the
running application ever authenticates as — ordinary, fully RLS-subject) and
`bookslot_migrator` (owns the tables, holds `BYPASSRLS`, used only for
migrations/seeders/backfills — never by the running app). Both are created
automatically by `docker/postgres/init/01-roles-and-database.sql` the first
time the `postgres` container's data volume initializes. This split is why
migrations are always run with `--database=pgsql_migrator` explicitly, never
against the application's own default connection.

```bash
composer ci:check     # lint + static analysis + the fast test suite
composer test:fast    # just the fast test suite (excludes @group slow)
composer test:tenant-isolation  # just the tenant-isolation suite
```

Tests run against a separate `bookslot_test` database (also created by the
same init script), never the local dev `bookslot` database — see
`docs/project-memory/07-testing-strategy.md`. There is no SQLite fallback
anywhere in this suite: the schema depends on `tstzrange`, GIST exclusion
constraints, and Row-Level Security, none of which SQLite supports.

## Releasing

After CI has passed for a commit on `main`, push a tag `vX.Y.Z` (or
`vX.Y.Z-rc.1`) on it. The release builds the API (`docker/api/Dockerfile`) and
frontend (`frontend/Dockerfile`) images, smoke tests them together
(`.github/scripts/smoke-test.sh` books an appointment, confirms its deposit,
finds it as the owner and has the queue worker send its reminder), publishes
those same images to `ghcr.io/<owner>/<repository>-api` and `-frontend`, and
creates a GitHub Release with their digests, SBOMs and build provenance.

### Create a studio

After the migrations, create each studio and its owner from the API image:

```bash
php artisan studio:create "North Studio" north-studio owner@example.com \
  --timezone=America/Toronto --currency=cad
```

It prompts for the owner's password (at least 12 characters), or reads
`STUDIO_OWNER_PASSWORD` when run without a terminal. The owner then signs in,
adds staff and services, and completes Stripe onboarding.

**These images are not ready to take real payments.** Without a real
`STRIPE_SECRET_KEY` the API uses the fake gateway, which reports every deposit
as paid, even with `APP_ENV=production`. A deployment also needs the scheduler
(`php artisan schedule:work` from the API image) alongside the queue worker;
the smoke test does not cover it.

The steps are in a shared workflow,
[release-workflows](https://github.com/yaeouk-rajab/release-workflows), pinned
to a commit in `.github/workflows/release.yml`. It signs the images, so verify
with it as the signer:

```bash
gh attestation verify oci://ghcr.io/<owner>/<repository>-api@<digest> \
  --repo <owner>/<repository> --signer-repo yaeouk-rajab/release-workflows
```

## Status

- **License:** Proprietary — All Rights Reserved. See [`LICENSE`](LICENSE).
  This is closed-source private software, not open source.
- **Track:** Private (this repository has no public counterpart and is not
  part of the public portfolio's framework-allocation-ledger process).
- **Code:** Laravel API scaffold, database schema/migrations, tenant-context
  plumbing, and the tenant-isolation test suite. No controllers, routes,
  Stripe integration, background jobs beyond the tenant-context mechanism
  itself, or frontend yet.
