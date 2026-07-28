# Grimmorts

Grimmorts is a persistent PvE MMO with an authoritative Phoenix 1.8.9 realm.
The active gameplay client is a fresh Godot 4.5 project; the existing
LiveView/React/Babylon browser client remains available as an account shell and
migration reference while native feature parity is built.

- [Architecture](docs/architecture.md)
- [Godot native client](clients/godot/README.md)
- [Native-client migration boundary](docs/native-client.md)
- [Gameplay field guide](docs/gameplay.md)
- [Operations and acceptance](docs/operations.md)
- [Vertical-slice acceptance status](docs/acceptance-status.md)

## OrbStack devcontainer

The development environment pins Elixir 1.20.1 on OTP 28, Node 24,
PostgreSQL 18, and Mailpit. It expects OrbStack's Docker compatibility and
automatic `*.orb.local` service domains.

```sh
cp .env.example .env
devcontainer up --workspace-folder .
```

The devcontainer installs dependencies, validates content, prepares the
database, builds assets, and starts Phoenix in the background. Development
verification and recovery messages are delivered through Mailpit. Open:

- Grimmorts: <https://web.grimmorts.orb.local>
- Health check: <https://web.grimmorts.orb.local/healthz>
- Mailpit: <http://localhost:8025>
- Development inbox redirect: <https://web.grimmorts.orb.local/dev/mailbox>

Phoenix's HTTP listener remains on port 4000 inside the container. OrbStack
terminates local HTTPS and forwards it using the
`dev.orbstack.http-port=4000` service label. Compose also publishes it at
`http://127.0.0.1:4400` for the native client without exposing that port beyond
the host.

To enter the container or inspect the Phoenix log:

```sh
devcontainer exec --workspace-folder . bash
devcontainer exec --workspace-folder . tail -f /tmp/grimmorts-phoenix.log
```

## Running without the devcontainer lifecycle

Start the supporting services, prepare the app once, then launch Phoenix:

```sh
docker compose up -d db mailpit web
docker compose exec web bin/setup
docker compose exec -d web bin/dev
```

For a completely local Elixir installation, start PostgreSQL yourself and run:

```sh
bin/setup
bin/dev
```

The database configuration accepts `DB_HOST`, `DB_PORT`, `DB_USER`,
`DB_PASSWORD`, `DB_NAME`, and `DB_TEST_NAME`. URL generation accepts
`PHX_HOST`, `PHX_URL_SCHEME`, and `PHX_URL_PORT`; the listening port is
controlled by `PORT`.

## Fresh Godot client

With the Compose realm running, launch the new project:

```sh
/Applications/Godot.app/Contents/MacOS/Godot --path clients/godot
```

Use an existing confirmed email/password account. Registration, confirmation,
and account recovery remain available in the browser during the migration. The
native project contains only purpose-built code and diagnostic geometry; no
scene, script, model, or asset was copied from the sibling prototype.

Validate it without opening the editor:

```sh
bin/check-godot
```

## Verification

Run the project checks from the devcontainer:

```sh
mix precommit
curl --fail http://localhost:4000/healthz
npm --prefix assets run e2e
```

The Playwright acceptance suite uses the real registration email delivered to
Mailpit, confirms the magic link, creates/selects a character, and verifies
that the game HUD joins authoritative channel state. It runs against Chromium
in desktop and touch-enabled tablet projects; see
[Local operations and acceptance](docs/operations.md#browser-acceptance).
