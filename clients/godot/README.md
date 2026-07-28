# Grimmorts native client

This is a fresh Godot 4.5 project for the native Grimmorts gameplay client. It
uses the existing Phoenix application as the authoritative realm; Godot owns
rendering, input, camera behavior, prediction, interpolation, and HUD
presentation only.

The sibling `mmo-grindy-click` project is not copied or embedded here.

## Run

Start the existing OrbStack Compose realm, then:

```sh
/Applications/Godot.app/Contents/MacOS/Godot --path clients/godot
```

The default native endpoint is `http://127.0.0.1:4400`. Compose publishes this
loopback-only port in addition to OrbStack's HTTPS domain. Override it when
needed:

```sh
GRIMMORTS_SERVER_URL=https://web.grimmorts.orb.local \
  /Applications/Godot.app/Contents/MacOS/Godot --path clients/godot
```

The first native account path supports existing email/password accounts.
Passwordless magic-link registration remains on the web during the migration.
The account bearer token stays in memory; the one-hour character gameplay token
is never persisted. Password login is refused over plain HTTP unless the realm
host is loopback, and an expired gameplay session returns cleanly to the roster
for re-entry.

## Controls

- Right-click ground: predict and request movement.
- Left-click an entity: select it.
- Right-click an entity: select and begin a basic attack.
- `1`–`0`: use the ten icon-only hotbar slots. Known abilities begin in
  slots `1`–`4`; empty slots do nothing.
- `B` or `/book` in chat: open the two-page ability book. Drag an ability icon
  onto the hotbar to bind it, right-click a slot to clear it, and hover any
  icon for its complete ability details.
- `Enter` or `/`: focus chat and command entry; `Escape` cancels it.
- Mouse wheel or pinch: clamped zoom.
- Middle-drag, edge-pan, or two-finger pan: pan the locked camera.
- `Space`: recenter on the hero.
- `S`: request an authoritative stop.

## Validation

```sh
bin/check-godot
```

The check imports/parses the project and runs dependency-free headless tests for
the server URL, coordinate contract, Phoenix socket URL and envelope, native API
response parsing, hotbar/loadout behavior, ability details, and main scene
composition.

With Phoenix running and a development password account available, exercise the
real native login → roster → character enter → Phoenix Channel → authoritative
movement path:

```sh
GRIMMORTS_SMOKE_EMAIL=you@example.test \
GRIMMORTS_SMOKE_PASSWORD='your development password' \
bin/smoke-godot
```

The current world uses diagnostic geometry intentionally. No model from another
project has been carried over. A licensed animated character/creature/environment
pack must pass the asset manifest and in-editor visual review before it replaces
the diagnostic meshes.
