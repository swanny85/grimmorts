# Gloamreach field guide

The vertical slice covers levels 1–5 in one public wilderness zone. A player
controls one hero; a party contains at most six total entities, including
hirelings.

## Controls

- Native desktop: right-click ground to move, click to select, contextual
  right-click to attack, `1`–`0` for the icon hotbar, `B` or `/book` for the
  ability book, mouse wheel to zoom, middle-drag or screen edge to pan, and
  `Space` to recenter. `Enter` or `/` focuses chat and command entry.
- Tablet: tap to move or select, pinch to zoom, two-finger pan, and tap the
  ability bar. Ground abilities enter an aim mode; the next world click or tap
  places the effect.
- Party rows are selectable targets for heals, buffs, and other friendly
  abilities. Corpses, NPCs, and waystones can be selected in the world or from
  their minimap markers.
- Camera rotation is disabled. Zoom and pan are clamped and the minimap remains
  north-up.

## Classes

| Class | Role | Signature contribution |
| --- | --- | --- |
| Vanguard | Tank | threat, taunt, guard, short stun |
| Cleric | Healer | direct healing, renewal, cleanse, resurrection |
| Rogue | Melee damage | sustained melee, burst, interrupt, escape |
| Ranger | Physical ranged | ranged pressure, root, volley, scouting |
| Wizard | Magical ranged | burst, area damage, root, group portal |
| Druid | Support/healing | healing, guard, root, group portal |
| Enchanter | Crowd control | lull, mez, stagger, resource restoration |

The server reads the four initial ability definitions for each class from
versioned content. The native client places them into hotbar slots `1`–`4` by
default, leaves `5`–`0` empty, and lets the player drag known ability icons from
the pageable book. Mez stops a creature until its timer ends or any damage
breaks it. Lull reduces social detection without erasing ordinary proximity
aggro.

## Campcraft

The Ash Gnawer camp has assist links, sight checks, social calls, patrol
positions, respawns, and the orange ultra-rare Embermaw. A disciplined pull
uses line of sight and lull to separate a target. A bad pull can be stabilized
with mez, tank threat, healing, or retreat orders.

NPC minimap colors are viewer-relative: green, light blue, blue, yellow, red,
and purple by level delta, with orange overriding all deltas for ultra-rares.
Party members remain visible across the zone, discovered waystones and corpses
remain mapped outside the nearby interest radius, and the active quest draws a
broad search area. A gold exclamation marker identifies the current
quest-giver without revealing exact kill or loot targets.
Road safety comes from guard placement and spawn density rather than a hidden
buff.

## Travel, death, and recovery

Wizard and Druid portals require a discovered anchor, ten seconds out of
combat, and eligible nearby party members. Damage or entering combat interrupts
the channel. With no explicit destination, the spell chooses the farthest
unlocked anchor, making Lanternwatch and Ashen Hollow a two-way route.

Death retains equipment and inventory, records a corpse, moves the spirit to
the bind shrine, and applies debt equal to five percent of the current level's
XP. Corpse recovery clears half of that debt and resurrection clears 80
percent. Unrecovered corpses return to the shrine after 30 minutes.
Spirit state, XP debt, and the owned corpse timer are checkpointed immediately
on death and reconstructed after a process or application restart.

After ten seconds without hostile activity, stationary players and hirelings
automatically rest and recover health and class resource in deterministic
two-second pulses. Moving characters recover resource more slowly; spirits,
active combatants, and characters channeling a portal do not recover.

The five-step starter chain begins with Road Warden Elowen, follows the safer
lantern road, teaches personal-loot decisions in the dangerous western
thicket, introduces deliberate camp pulls, and ends at Embermaw. The journal
provides broad area directions and counts rather than exact objective pins.

## Parties and hirelings

The party leader can recruit a missing role from the seven role templates
through Captain Orra in Briarwatch. Provisioner Ina and Captain Orra are
selectable town-service NPCs; the recruiter HUD is the first service UI.
Humans and active hirelings share the
six-entity cap. Hirelings accept follow, hold, assist, crowd-control, pull, and
retreat orders and otherwise run deterministic role AI.

Creating or joining a party pins it to the leader's current public instance.
An already connected member in another overflow instance is handed off live,
receives a full authoritative snapshot, and keeps the same gameplay session.

Each contract is billed every ten minutes. The fee is atomically divided among
human party members; if every share cannot be paid, nobody is charged and the
HUD warns the party about the 60-second dismissal grace period.

## Loot and inventory

Eligible humans receive independent personal allocations. Coin is split among
nearby humans through an idempotent ledger; hirelings receive neither loot nor
coin. Taking an offer transfers it atomically. Leaving releases it immediately;
untouched offers become public after 60 seconds. Public drops expire after five
minutes and use an atomic proximity-qualified claim.

Characters have 16 equipment slots, four bag positions, and an eight-slot
starter satchel. Bags cannot nest. Dropping a bag preserves its contents in one
ground container with a 30-second owner window; destroying it requires the
explicit confirmed API and removes the complete contents transactionally.
The drop position is read directly from the active zone process, never from a
browser coordinate or a potentially stale checkpoint.
Select an item in the inventory and then choose an empty compatible equipment
or bag slot to move it.

## Chat

Supported commands are:

`/invite <name>`, `/accept`, `/decline`, `/leave`, `/kick <name>`,
`/promote <name>`, `/group <message>`, `/say <message>`,
`/tell <name> <message>`, `/reply <message>`, and `/help`.

Character names are globally unique through a case-insensitive normalized
column. Chat topics independently verify character and party membership.
