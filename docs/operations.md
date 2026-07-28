# Local operations and acceptance

## Bring up the realm

From a clean checkout with OrbStack running:

```sh
cp .env.example .env
devcontainer up --workspace-folder .
```

The lifecycle installs locked Mix/npm dependencies, creates and migrates the
database, validates/builds assets, and starts Phoenix. Open
`https://web.grimmorts.orb.local`; OrbStack terminates HTTPS and forwards to
the web service on port 4000. Mailpit is available on `http://localhost:8025`.

Useful checks from inside the devcontainer:

```sh
mix grimmorts.content.validate
mix ecto.migrations
mix precommit
curl --fail http://127.0.0.1:4000/healthz
```

`mix precommit` compiles with warnings as errors, formats the repository, runs
ExUnit/property tests, type-checks the client, and runs the checked-in Node
client tests. Run `npm --prefix assets run build` when validating the generated
browser bundle itself.

## Native Godot acceptance

Compose exposes Phoenix to native processes on the loopback-only
`http://127.0.0.1:4400` endpoint. With the realm running, launch the fresh
project:

```sh
/Applications/Godot.app/Contents/MacOS/Godot --path clients/godot
```

The current native flow accepts an existing confirmed email/password account,
lists and creates characters, enters the selected character, and connects to
the same authoritative `zone:public` channel used by the browser client.
Browser registration, email confirmation, and recovery remain available at the
OrbStack address during migration.

Run import, parser, scene-composition, coordinate, API-contract, and Phoenix
framing checks headlessly:

```sh
bin/check-godot
```

To exercise the real login-to-authoritative-movement path:

```sh
GRIMMORTS_SMOKE_EMAIL=you@example.test \
GRIMMORTS_SMOKE_PASSWORD='your development password' \
bin/smoke-godot
```

The account token and one-hour gameplay token remain in memory. Do not place
either value in project settings, `.env`, screenshots, or committed smoke-test
fixtures.

## Browser acceptance

The devcontainer image installs the Chromium revision pinned by Playwright
1.60.0 together with its Linux runtime libraries. With the Compose realm
running, execute the acceptance suite from the repository root:

```sh
npm --prefix assets run e2e
```

Playwright starts Phoenix when port 4000 is idle and reuses the devcontainer's
background server otherwise. Mailpit must be reachable because authentication
is exercised through the real registration and confirmation email. The helper
derives its default address from `MAILER_HOST` in the web container and uses
`http://127.0.0.1:8025` outside Compose.

Useful overrides and debugging commands:

```sh
PLAYWRIGHT_BASE_URL=https://web.grimmorts.orb.local \
PLAYWRIGHT_SKIP_WEBSERVER=1 \
MAILPIT_URL=http://mailpit:8025 \
npm --prefix assets run e2e

npm --prefix assets run e2e:headed
npm --prefix assets run e2e:report
```

Both desktop Chromium (1440×900) and a touch-enabled tablet Chromium
(1024×768) run the same deterministic flows:

1. authenticated roster routes redirect an anonymous visitor;
2. registration submits through LiveView;
3. the confirmation link is read from Mailpit and submitted normally;
4. the eight-slot roster creates and selects a Wizard;
5. `/api/game/bootstrap` returns the selected durable character and protocol;
6. `/game` mounts the Babylon canvas and reaches `Realm online` through the
   authenticated Phoenix game socket;
7. the overlapping Captain Orra minimap marker remains clickable at spawn;
8. ally targeting and the 16 equipment/four bag/eight starter-bag slot contract
   render from durable and authoritative state; and
9. a Wizard ground-target ability enters explicit world-aim mode; and
10. the leader recruits two distinct missing roles, selects each hireling,
    issues a retreat order to the intended entity, and dismisses only the
    selected contract.

There is no test-only authentication endpoint, seeded shared account, or
production bypass. Each browser project generates a unique account and
character. Failure artifacts (trace, screenshot, video, and HTML report) are
written beneath `.playwright/` and ignored by Git.

## Runtime roles

The local slice starts every role. A later release may start the same code with
role-specific child lists:

- gateway: Endpoint, sockets, PubSub, Presence;
- simulation: registry, zone supervisor, world manager;
- worker: Oban queues and outbox dispatch; and
- all: the default modular-monolith release.

No role is a separate service boundary yet.

## Capacity and failure checks

`mix grimmorts.load_test --players 1000 --seconds 1800` drives the equivalent of
30 minutes through deterministic zone simulations without browser, socket, or
database overhead. It distributes exactly 1,000 players across 17 instances
and fails if p99 tick duration exceeds 25 ms.

`scripts/load/socket_bots.mjs` is the separate real-network soak harness. Give
it a JSON array or newline-delimited file containing one server-issued token
per distinct selected character; reusing one token would correctly violate the
single-session invariant.

```sh
GAME_SOCKET_TOKENS_FILE=/secure/path/load-tokens.json \
PLAYERS=1000 DURATION_SECONDS=1800 \
node scripts/load/socket_bots.mjs
```

Never commit the token file. The deterministic capacity gate can run on every
change; the provisioned socket soak remains a release acceptance drill.

For a failure drill:

1. join a character and record its position, items, and currency;
2. terminate its zone process and verify the supervisor restarts it;
3. with leases enabled, expire the lease and verify the fenced owner stops;
4. restart Phoenix and reconnect;
5. suspend and resume the browser;
6. confirm no reward, split, contract period, or loot claim duplicated.

Position may roll back to the latest checkpoint. Valuable inventory and
currency must never roll back after an acknowledged mutation.

## Observability

Telemetry records Phoenix request/channel timings, Ecto query timings, VM
queues and memory, and each zone's tick duration, entity count, and player
count. The load-test acceptance target is p99 below 25 ms at 60 players with no
sustained process mailbox growth.

The `/healthz` probe is deliberately public and only reports application
health. It does not expose database credentials, session data, or realm state.
