# Grimmorts vertical-slice architecture

## Runtime shape

Grimmorts is a Phoenix modular monolith. The deployment unit remains one OTP
release, while supervision boundaries keep the gateway, simulation, persistence,
and background-worker responsibilities separable.

```mermaid
flowchart LR
  Godot["Godot native gameplay client"] -->|"native API + /game_socket"| Gateway["Phoenix endpoint"]
  Browser["LiveView account shell + browser gameplay"] -->|"HTTPS + /game_socket"| Gateway
  Gateway --> Socket["Phoenix socket"]
  Socket --> Channel["Game / chat channels"]
  Channel --> Manager["World manager"]
  Manager --> Zone["One ZoneServer per instance"]
  Zone --> Pure["20 Hz pure simulation"]
  Zone --> PubSub["10 Hz PubSub frames"]
  PubSub --> Channel
  Channel --> Gateway
  Channel --> Contexts["Persistent contexts"]
  Contexts --> PostgreSQL[(PostgreSQL 18)]
  Workers["Oban workers"] --> Contexts
  Content["JSON Schema-validated content"] --> ETS["Versioned ETS"]
  ETS --> Zone
```

The first realm runs one `gloamreach-N` public instance and creates overflow
instances before the hard 60-player cap. Party identifiers are sticky in the
world manager so all six members enter the same instance. Party creation binds
the identifier to the online leader's instance. If an already connected member
accepts from another overflow, the game channel carries authoritative character
state into the party instance, silently detaches the old entity, and sends a
`ZoneTransfer` plus full snapshot without replacing the gameplay session.

## Trust boundary

Every client sends intentions, never outcomes. The native client authenticates
through the isolated `/api/native/v1` bearer boundary, while browser account
flows retain secure cookie sessions and CSRF protection. A gameplay socket
token is:

- signed by Phoenix;
- short lived;
- bound to the account, selected character, protocol version, and a random
  in-memory gameplay-session identifier;
- revoked when a replacement token is issued; and
- accepted by only one live gameplay channel for that character.

Native password verification is protected by a supervised, node-local
fixed-window limiter keyed independently by remote IP and an opaque
normalized-email fingerprint. A future multi-node deployment may move this
disposable boundary to DragonflyDB without moving account or economic truth out
of PostgreSQL.

The game channel reloads the character through an account-scoped query and
ignores client-supplied identity, level, class, location, or party membership.
It rate-limits input, rejects stale/future ticks and duplicate sequences, and
overwrites the actor entity ID before a command reaches the simulation.

## Simulation and networking

`Grimmorts.Simulation.step/1` is deterministic over immutable state. Positions
are quantized integer centimetres. Zone processes schedule absolute 50 ms
deadlines, publish at 10 Hz, and record five seconds of frames for reconnects.
The client predicts presentation locally while the server owns movement,
targets, range, status effects, cooldowns, health, deaths, and ports.
The starter zone's baked waypoint graph supplies canonical A* corridors.
Intersecting segments are repaired through a deterministic obstacle-corner
visibility graph, and every fixed-step move independently refuses an
out-of-bounds or wall-crossing segment.
Out-of-combat recovery is part of the same fixed-step state: hostile activity
starts a deterministic lockout, then stationary players and hirelings rest in
fixed pulses while travelers recover resource more slowly.

JSON is retained for low-frequency chat, group, session, and loot events. The
checked-in Protocol Buffers schema defines versioned binary command and state
frames for the high-frequency path. The fresh Godot milestone initially uses
the same JSON gameplay frames with `binary_frames: false`; it moves to the
existing Phoenix V2 binary envelope and Protocol Buffer schema after native
movement and combat feel are accepted. Slow channel transports coalesce
snapshots instead of building an unbounded mailbox.

Realm chat uses Phoenix Presence, while party membership, invitations,
hireling-contract warnings, and newly available personal loot are forwarded to
the character's active gameplay session. A reconnect rejoins with the most
recent server tick; the server resumes from its five-second frame history when
possible and otherwise supplies a current full snapshot.

Game channels monitor their owning zone. A supervised zone crash keeps the
channel alive, rejects commands during recovery, rejoins the replacement with a
new ephemeral entity ID, and sends a `ZoneTransfer` followed by a full
snapshot. Frame-history high-water marks prevent server ticks and reward IDs
from rewinding during that handoff.

## Persistence and economic safety

Durable game records use UUIDs; simulation entities use ephemeral 32-bit IDs.
Transactions and database constraints protect character slots, normalized
names, reward keys, billing periods, currency entries, loot claims, bag
containers, party membership, and outbox events.

Position and resources are checkpoints, not per-tick writes. Inventory,
currency, loot ownership, and contract charges commit before success is
acknowledged. Death is a valuable checkpoint exception: spirit state, XP debt,
and the owned corpse position/remaining timer persist synchronously before the
death frame is delivered. Every economic mutation has a stable idempotency key.

Accepted authenticated say, group, and tell messages are also stored as
immutable moderation records with sender/recipient display-name snapshots.
Bag drops obtain the character's live instance and coordinates from its
`ZoneServer` immediately before the atomic container mutation; client or stale
checkpoint positions never enter that transaction.

## Content and assets

Classes, abilities, items, NPCs, loot tables, camps, quests, and zone metadata
live under `priv/game_content/v1`. Startup validates each document against the
checked-in JSON Schema before swapping the active ETS table. A zone pins the
resulting content version for its lifetime.

Both current presentation clients use project-owned diagnostic geometry and
therefore have no third-party art dependency. The browser manifest is
`priv/static/game/assets.json`; the fresh native-client manifest is
`clients/godot/assets/manifest.json`. Any future GLB, KTX2, audio, or UI pack
must record its source, license, and replacement ID before use.

## Multi-node path

Zone leases use a PostgreSQL row, owner node, expiry, and fencing generation.
Lease ownership is disabled for the single-node local slice and can be enabled
for multi-node tests. A stale generation cannot renew or release a newer owner.
Raid support composes multiple unchanged six-entity parties rather than
changing party invariants.

## Cache boundary

Hot zone state stays inside its owning BEAM process and read-optimized content
stays in ETS, avoiding a network hop on every simulation tick. PostgreSQL
remains authoritative for inventory, loot, currency, contracts, and every other
durable or transactional record.

DragonflyDB is the preferred Redis-compatible option if realm-wide profiling
later shows a need for shared rate limits, matchmaking queues, or reconnect
caches across independent BEAM clusters. It must remain a disposable cache and
must never become the source of truth for economic mutations.
