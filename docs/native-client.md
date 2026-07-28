# Native client migration

The Godot client under `clients/godot/` is a new presentation client for the
same authoritative Phoenix realm.

## Boundary

Phoenix continues to own account identity, character slots, durable bootstrap,
movement validation, fixed-step simulation, combat, AI, groups, chat, loot,
inventory, currency, quests, checkpoints, and zone assignment. Godot sends
intent and renders acknowledged state.

The native launch API is isolated under `/api/native/v1`:

- `POST /session` authenticates an existing email/password account and returns
  a revocable bearer session. A supervised node-local limiter checks both
  remote IP and an opaque normalized-email fingerprint before BCrypt.
- `GET /session` refreshes account and roster state.
- `DELETE /session` revokes that native account session.
- `GET /characters` lists the eight-slot roster.
- `POST /characters` creates a character through the existing Characters
  context.
- `POST /characters/:id/enter` selects an owned character and returns the
  durable bootstrap plus a fresh one-hour, in-memory gameplay token.

Gameplay then connects directly to
`/game_socket/websocket?vsn=2.0.0`, joins `zone:public`, and initially requests
JSON state frames with `binary_frames: false`. This proves camera, movement,
targeting, combat, reconnect, and presentation without creating a second
protocol implementation prematurely. Phoenix V2 binary envelopes and the
checked-in Protocol Buffer schema follow after the native feel is accepted.

Compose publishes Phoenix on loopback port `4400` for the native development
client while retaining `https://web.grimmorts.orb.local` for browsers. This
avoids coupling Godot development to OrbStack's local TLS trust store. Godot
refuses password login over non-loopback HTTP.

## Deliberate migration order

1. Native login, roster, character entry, fixed camera, movement, targeting,
   basic attack, a ten-slot `1`–`0` icon hotbar, the `B`/`/book` ability
   grimoire, state deltas, and minimap.
2. Proper licensed GLB characters, creatures, terrain, animation state, effects,
   and audio; diagnostic geometry is not an art direction.
3. Reconnect/resume hardening and Protocol Buffer frames.
4. Chat, party controls, loot, inventory, quests, hirelings, ports, and death
   recovery.
5. Signed desktop exports and native patch distribution.

The browser client remains available during the transition for magic-link
registration, account recovery, and feature comparison. It should not be
removed until the native client has equivalent acceptance coverage.

## DragonflyDB

PostgreSQL remains authoritative for characters, items, coin, quest progress,
and every idempotent economic transaction. DragonflyDB is a sensible later home
for disposable multi-node gameplay-session, revocation, presence, reconnect,
and sequence state. It is not required for the single-node native development
loop and is not on the critical path for this first client.
