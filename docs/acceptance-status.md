# Vertical-slice acceptance status

This repository is a playable local vertical slice, not a production MMO
launch. The durable and authoritative boundaries described in the architecture
document are implemented for the first public Gloamreach zone.

## Implemented and exercised

- verified passwordless/email authentication, account recovery, and an
  eight-slot character roster;
- a fresh Godot 4.5 client with native password login, the eight-slot roster,
  character creation/entry, a locked isometric camera, right-click movement,
  targeting, a ten-slot 1–0 icon hotbar, a pageable ability book opened by
  `B` or `/book`, prediction/interpolation, reconnect, and a north-up minimap;
- an isolated bearer-authenticated native API and short-lived gameplay-token
  handoff which reuse the existing Accounts, Characters, bootstrap, and
  authoritative zone boundaries;
- React/Babylon gameplay with fixed camera, desktop and tablet controls,
  authoritative movement, targeting, ability aim mode, minimap, and reconnect;
- seven level 1–5 classes, deterministic combat/threat/status simulation,
  camps, lull, mez, death/debt/corpses, ports, and out-of-combat recovery;
- the five-step grind-weighted quest chain with journal directions, broad map
  areas, personal-loot progression, and the rare boss;
- six-entity parties, live overflow-instance co-location, slash commands,
  selectable role AI hirelings, missing-role recruitment, atomic billing, and
  dismissal grace;
- personal loot, public release/claims, idempotent coin splits, 16 equipment
  slots, four bag slots, atomic bag drops/destruction, and authoritative drop
  positions;
- PostgreSQL durability, content-version validation/ETS loading, frame history,
  zone crash recovery, leases/fencing, moderation records, checkpoints, and
  transactional outbox seams; and
- the pinned OrbStack devcontainer, health probe, Mailpit workflow, deterministic
  1,000-player capacity driver, and real-socket soak harness.

The automated browser suite uses real Mailpit confirmation links. It runs at
desktop and touch-tablet Chromium viewports and covers authentication,
character creation/selection, authoritative socket join, minimap targeting,
inventory shape, ground aiming, multi-hireling selection/orders, and targeted
dismissal.

The dependency-free Godot headless suite covers project import, scene
composition, coordinates, native API response parsing, Phoenix framing, hotbar
assignment, and ability tooltip details. A separate online smoke exercises
real password login, roster retrieval, character entry, channel join, and an
authoritative `MoveTo` against the running Compose realm.

## Release drills still required

- Provision 1,000 distinct selected-character tokens and run the 30-minute
  real WebSocket soak; the checked-in deterministic driver is not a substitute
  for transport/database load.
- Exercise multi-host lease expiry and live cross-node ownership transfer. The
  local test suite covers fencing and supervised in-process zone recovery.
- Run the complete long-form gameplay journey—party invitation, camp wipe,
  recovery, loot/equip, bag drop/destroy, and group port—in Firefox, Safari,
  and physical tablet browsers. Current Playwright automation uses Chromium.
- Give the native client full feature parity for chat, parties, loot,
  inventory, quests, hirelings, ports, and death recovery, then add native
  long-form acceptance coverage.
- Replace diagnostic native geometry with a licensed animated hero, creature,
  environment, effects, and audio set. Native rendering alone is not the
  visual-quality solution; assets and animation direction remain a deliberate
  production phase.
- Complete real-render and input-feel QA in the unlocked Godot editor and in a
  signed macOS build. Headless validation does not assess visual quality.
- Build the planned Blender/glTF/KTX2 production-asset pipeline when final art
  exists.
- Replace the starter waypoint/obstacle visibility graph with the shared baked
  production navmesh once final terrain geometry exists. The current server
  route is deterministic and wall-safe but is not a Recast terrain bake.
- Build a full vendor purchase/sale economy. Provisioner Ina is currently a
  selectable service boundary rather than a commerce screen.

Raids, PvP, guilds, trading, crafting, auction houses, multiple production
regions, and cloud deployment remain intentionally outside this slice.
