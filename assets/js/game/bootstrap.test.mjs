import assert from "node:assert/strict";
import test from "node:test";

import {
  GameApiError,
  fetchGameBootstrap,
  parseGameBootstrap,
  performGameAction,
} from "./bootstrap.ts";

const character = {
  id: "character-1",
  name: "True Aster",
  class_key: "cleric",
  level: 3,
  experience: 125,
  experience_debt: 4,
  coin: 80,
  zone_key: "gloamreach",
  position: {x: 1200, y: 0, z: -400},
  bind_zone_key: "gloamreach",
  unlocked_anchors: ["lanternwatch"],
};

const payload = {
  api_version: 1,
  server_time: "2026-07-27T18:00:00Z",
  session: {socket_path: "/game_socket", protocol_version: 1},
  character,
  zone_assignment: null,
  party: {
    id: "party-1",
    leader_character_id: character.id,
    capacity: 6,
    members: [{character, role: "leader", joined_at: null}],
    hirelings: [
      {
        id: "hireling-1",
        entity_id: 7001,
        npc_key: "road_warden",
        name: "Road Warden",
        class_key: "vanguard",
        role_key: "tank",
        status: "active",
        periodic_fee: 12,
        next_charge_at: "2026-07-27T18:10:00Z",
        dismiss_at: null,
        actions: {
          dismiss: {
            method: "DELETE",
            path: "/api/game/hirelings/hireling-1",
          },
        },
      },
    ],
  },
  recruiter: {
    id: "lanternwatch_recruiter",
    name: "Quartermaster Rowan",
    zone_key: "gloamreach",
    position: {x: -4200, z: -7200},
    radius: 900,
    qualified: true,
    unavailable_reason: null,
    billing_period_seconds: 600,
    offerings: [
      {
        id: "road_warden",
        name: "Road Warden",
        class_key: "vanguard",
        role_key: "tank",
        periodic_fee: 12,
        summary: "A steady shield for dangerous roads.",
        action: {
          method: "POST",
          path: "/api/game/hirelings",
          body: {catalog_id: "road_warden"},
        },
      },
    ],
  },
  inventory: {
    equipment_slot_count: 16,
    bag_slot_count: 4,
    move_contract: {
      method: "POST",
      path_template: "/api/game/items/{item_id}/move",
      body: {
        destination: {
          location: "equipment | bag | bag_content | inventory",
          equipment_slot: "required for equipment",
          container_item_id: "required for bag_content",
          slot_index: "required for bag, bag_content, or inventory",
        },
      },
    },
    equipment: [{slot: "primary", item: null}],
    bags: [
      {
        slot_index: 0,
        bag: {
          id: "bag-1",
          template_key: "starter_satchel",
          quantity: 1,
          durability: null,
          container_capacity: 8,
          metadata: {bound: true},
          actions: {
            move: {method: "POST", path: "/api/game/items/bag-1/move"},
            drop: {method: "POST", path: "/api/game/bags/bag-1/drop"},
            destroy: {method: "DELETE", path: "/api/game/bags/bag-1"},
          },
          contents: [],
        },
      },
    ],
  },
  quests: [
    {
      id: "quest-1",
      quest_key: "beyond_the_lanterns",
      status: "active",
      objectives: {kills: 2, required: 3},
      completed_at: null,
    },
  ],
  pending_loot: [
    {
      id: "loot-1",
      source_key: "ash_gnawer:42",
      template_key: "mossbound_staff",
      status: "offered",
      offered_at: "2026-07-27T18:00:00Z",
      releases_at: "2026-07-27T18:01:00Z",
      decided_at: null,
      actions: {
        take: {
          method: "POST",
          path: "/api/game/loot/loot-1/decision",
          body: {decision: "taken"},
        },
        leave: {
          method: "POST",
          path: "/api/game/loot/loot-1/decision",
          body: {decision: "released"},
        },
      },
    },
  ],
  public_loot: [
    {
      id: "drop-1",
      item_instance_id: "item-1",
      item: {
        id: "item-1",
        template_key: "rune_woven_cloak",
        quantity: 1,
        durability: null,
        container_capacity: null,
        metadata: {},
        actions: {
          move: {method: "POST", path: "/api/game/items/item-1/move"},
        },
      },
      zone_key: "gloamreach",
      zone_instance_key: "gloamreach-1",
      position: {x: 1250, y: 0, z: -400},
      owner_until: null,
      expires_at: "2026-07-27T18:05:00Z",
      actions: {
        claim: {
          method: "POST",
          path: "/api/game/public-loot/drop-1/claim",
        },
      },
    },
  ],
};

test("parses durable party, inventory IDs, quests, and loot actions", () => {
  const state = parseGameBootstrap(payload);

  assert.equal(state.character.id, "character-1");
  assert.equal(state.party.hirelings[0].npc_key, "road_warden");
  assert.equal(state.party.hirelings[0].entity_id, 7001);
  assert.equal(
    state.party.hirelings[0].actions.dismiss.path,
    "/api/game/hirelings/hireling-1",
  );
  assert.equal(state.recruiter.billing_period_seconds, 600);
  assert.deepEqual(state.recruiter.offerings[0].action.body, {
    catalog_id: "road_warden",
  });
  assert.equal(state.inventory.bags[0].bag.id, "bag-1");
  assert.equal(
    state.inventory.bags[0].bag.actions.destroy.path,
    "/api/game/bags/bag-1",
  );
  assert.equal(
    state.inventory.move_contract.path_template,
    "/api/game/items/{item_id}/move",
  );
  assert.equal(state.quests[0].objectives.required, 3);
  assert.deepEqual(state.pending_loot[0].actions.take.body, {
    decision: "taken",
  });
  assert.equal(
    state.public_loot[0].actions.claim.path,
    "/api/game/public-loot/drop-1/claim",
  );
});

test("bootstrap fetch is same-origin and never rotates or sends a socket token", async () => {
  let request;
  const fetcher = async (input, init) => {
    request = {input, init};
    return Response.json(payload);
  };

  const state = await fetchGameBootstrap(undefined, fetcher);

  assert.equal(state.character.name, "True Aster");
  assert.equal(request.input, "/api/game/bootstrap");
  assert.equal(request.init.credentials, "same-origin");
  assert.equal(request.init.method, "GET");
  assert.equal(request.init.headers.accept, "application/json");
  assert.equal(request.init.headers.authorization, undefined);
});

test("performs only returned game actions with CSRF and supports confirmation bodies", async () => {
  let request;
  const fetcher = async (input, init) => {
    request = {input, init};
    return Response.json({status: "destroyed"});
  };

  await performGameAction(
    {method: "DELETE", path: "/api/game/bags/bag-1"},
    "csrf-value",
    {confirmation: "destroy:bag-1"},
    fetcher,
  );

  assert.equal(request.input, "/api/game/bags/bag-1");
  assert.equal(request.init.credentials, "same-origin");
  assert.equal(request.init.headers["x-csrf-token"], "csrf-value");
  assert.equal(request.init.body, '{"confirmation":"destroy:bag-1"}');

  await assert.rejects(
    performGameAction(
      {method: "DELETE", path: "https://host.invalid/api/game/bags/bag-1"},
      "csrf-value",
      undefined,
      fetcher,
    ),
    /invalid game API action/,
  );
});

test("preserves structured confirmation challenges from API failures", async () => {
  const fetcher = async () =>
    Response.json(
      {
        error: {
          code: "confirmation_required",
          details: {confirmation: "destroy:bag-1"},
        },
      },
      {status: 422},
    );

  await assert.rejects(
    performGameAction(
      {method: "DELETE", path: "/api/game/bags/bag-1"},
      "csrf-value",
      undefined,
      fetcher,
    ),
    error => {
      assert.ok(error instanceof GameApiError);
      assert.equal(error.status, 422);
      assert.equal(error.code, "confirmation_required");
      assert.equal(error.details.confirmation, "destroy:bag-1");
      return true;
    },
  );
});
