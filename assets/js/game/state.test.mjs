import assert from "node:assert/strict";
import test from "node:test";

import {
  applyServerMessage,
  emptyWorldState,
  rebindNetworkId,
  selectNpcMarkers,
  selectPartyMembers,
  selectPlayer,
  selectTarget,
} from "./state.ts";

const player = {
  id: 10_000,
  kind: "player",
  name: "Aster",
  class_id: "cleric",
  npc_id: null,
  level: 3,
  x: 100,
  z: 200,
  hp: 90,
  max_hp: 120,
  resource: 40,
  max_resource: 100,
  target_id: 1_001,
  group_id: "party-1",
  con_color: null,
  ultra_rare: false,
  dead: false,
  spirit: false,
  statuses: [],
};

const npc = {
  id: 1_001,
  kind: "npc",
  name: "Ash Gnawer",
  class_id: null,
  npc_id: "ash_gnawer",
  level: 2,
  x: 300,
  z: 400,
  hp: 80,
  max_hp: 100,
  resource: 100,
  max_resource: 100,
  target_id: null,
  group_id: null,
  con_color: "light_blue",
  ultra_rare: false,
  dead: false,
  spirit: false,
  statuses: [],
};

test("join snapshots establish identity and normalized entity state", () => {
  const state = applyServerMessage(emptyWorldState(), "JoinSnapshot", {
    network_id: 10_000,
    snapshot: {
      server_tick: 20,
      zone_id: "gloamreach",
      instance_id: "gloamreach-1",
      entities: [player, npc],
    },
  });

  assert.equal(selectPlayer(state)?.name, "Aster");
  assert.equal(state.serverTick, 20);
  assert.equal(state.entities.get(1_001)?.con_color, "light-blue");
});

test("deltas merge changed entities and remove entities atomically", () => {
  const joined = applyServerMessage(emptyWorldState(), "JoinSnapshot", {
    network_id: 10_000,
    snapshot: {server_tick: 20, entities: [player, npc]},
  });

  const next = applyServerMessage(joined, "StateDelta", {
    server_tick: 22,
    baseline_tick: 20,
    entities: [{...player, hp: 60, resource: 25}],
    removed_entity_ids: [1_001],
  });

  assert.equal(selectPlayer(next)?.hp, 60);
  assert.equal(selectPlayer(next)?.resource, 25);
  assert.equal(next.entities.has(1_001), false);
});

test("zone recovery rebinds viewer identity before a replacement full snapshot", () => {
  const joined = applyServerMessage(emptyWorldState(), "JoinSnapshot", {
    network_id: 10_000,
    snapshot: {server_tick: 20, entities: [player, npc]},
  });

  const rebound = rebindNetworkId(joined, 10_042);
  const recoveredPlayer = {...player, id: 10_042, x: 450, z: 550};

  const recovered = applyServerMessage(rebound, "FullSnapshot", {
    full_snapshot: true,
    server_tick: 24,
    entities: [recoveredPlayer, npc],
  });

  assert.equal(recovered.networkId, 10_042);
  assert.equal(selectPlayer(recovered)?.name, "Aster");
  assert.equal(selectPlayer(recovered)?.x, 450);
});

test("selectors expose server health, resources, party, and target values", () => {
  const hireling = {
    ...player,
    id: 10_001,
    kind: "hireling",
    name: "Thorn",
    class_id: "ranger",
    hp: 50,
    max_hp: 100,
  };

  const state = applyServerMessage(emptyWorldState(), "JoinSnapshot", {
    network_id: 10_000,
    snapshot: {server_tick: 20, entities: [player, hireling, npc]},
  });
  const identity = point => point;

  assert.deepEqual(
    selectPartyMembers(state, identity).map(member => member.name),
    ["Aster", "Thorn"],
  );
  assert.equal(selectNpcMarkers(state, identity)[0]?.health, 80);
  assert.deepEqual(selectTarget(state, "1001"), {
    id: "1001",
    name: "Ash Gnawer",
    kind: "npc",
    level: 2,
    con: "light-blue",
    health: 80,
    currentHealth: 80,
    maxHealth: 100,
    rare: false,
    friendly: false,
  });

  assert.deepEqual(selectTarget(state, "10001"), {
    id: "10001",
    name: "Thorn",
    kind: "hireling",
    level: 3,
    con: "yellow",
    health: 50,
    currentHealth: 50,
    maxHealth: 100,
    rare: false,
    friendly: true,
  });
});

test("selectors expose interactive anchors and recoverable corpses", () => {
  const anchor = {
    ...npc,
    id: 1_009,
    kind: "anchor",
    name: "Ashen Hollow Waystone",
    hp: 1,
    max_hp: 1,
    interaction_id: "port_anchor",
  };
  const corpse = {
    ...npc,
    id: 30_001,
    kind: "corpse",
    name: "Aster's corpse",
    hp: 1,
    max_hp: 1,
    interaction_id: null,
  };
  const state = applyServerMessage(emptyWorldState(), "JoinSnapshot", {
    network_id: 10_000,
    snapshot: {server_tick: 20, entities: [player, anchor, corpse]},
  });
  const identity = point => point;
  const markers = selectNpcMarkers(state, identity);

  assert.deepEqual(
    markers.map(marker => [marker.kind, marker.interactionId]),
    [
      ["anchor", "port_anchor"],
      ["corpse", "corpse_recovery"],
    ],
  );
  assert.equal(selectTarget(state, "1009")?.kind, "anchor");
  assert.equal(selectTarget(state, "30001")?.interactionId, "corpse_recovery");
});
