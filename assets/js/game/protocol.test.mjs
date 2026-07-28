import assert from "node:assert/strict";
import test from "node:test";

import {decodeStateFrame, encodeClientCommand} from "./protocol.ts";

test("encodes gameplay commands with the pinned ClientCommand field layout", () => {
  const bytes = new Uint8Array(
    encodeClientCommand({
      protocolVersion: 1,
      clientSeq: 12,
      serverTick: 40,
      type: "move_to",
      x: -220,
      z: 140,
    }),
  );

  assert.equal(
    Buffer.from(bytes).toString("hex"),
    "0801100c182822076d6f76655f746f38b703409802",
  );
});

test("encodes a group-port destination in the versioned command option", () => {
  const bytes = Buffer.from(
    encodeClientCommand({
      protocolVersion: 1,
      clientSeq: 13,
      serverTick: 41,
      type: "cast_ability",
      abilityId: "ley_step",
      option: "ashen_hollow",
    }),
  );

  assert.equal(bytes.includes(Buffer.from("ley_step")), true);
  assert.equal(bytes.includes(Buffer.from("ashen_hollow")), true);
});

test("decodes StateFrame entities, party identity, con color, and removals", () => {
  const entity = message([
    uint(1, 1_001),
    string(2, "npc"),
    string(3, "Ash Gnawer"),
    uint(6, 2),
    sint(7, 300),
    sint(8, -400),
    sint(9, 80),
    sint(10, 100),
    string(17, "light_blue"),
    string(18, "party-1"),
    string(22, "road_warden"),
  ]);

  const frame = message([
    uint(1, 1),
    string(3, "gloamreach"),
    uint(5, 22),
    uint(6, 20),
    bytes(9, entity),
    uint(10, 999),
    bytes(11, new TextEncoder().encode('[{"type":"hit"}]')),
  ]);
  const decoded = decodeStateFrame(frame);

  assert.equal(decoded.server_tick, 22);
  assert.equal(decoded.baseline_tick, 20);
  assert.equal(decoded.entities[0]?.name, "Ash Gnawer");
  assert.equal(decoded.entities[0]?.con_color, "light_blue");
  assert.equal(decoded.entities[0]?.group_id, "party-1");
  assert.equal(decoded.entities[0]?.interaction_id, "road_warden");
  assert.deepEqual(decoded.removed_entity_ids, [999]);
  assert.deepEqual(decoded.events, [{type: "hit"}]);
});

function uint(field, value) {
  return [...varint((field << 3) | 0), ...varint(value)];
}

function sint(field, value) {
  const encoded = (BigInt(value) << 1n) ^ (BigInt(value) >> 31n);
  return [...varint((field << 3) | 0), ...varint(encoded)];
}

function string(field, value) {
  return bytes(field, new TextEncoder().encode(value));
}

function bytes(field, value) {
  return [...varint((field << 3) | 2), ...varint(value.length), ...value];
}

function message(parts) {
  return Uint8Array.from(parts.flat());
}

function varint(value) {
  let remaining = BigInt.asUintN(64, BigInt(value));
  const output = [];

  while (remaining > 0x7fn) {
    output.push(Number((remaining & 0x7fn) | 0x80n));
    remaining >>= 7n;
  }

  output.push(Number(remaining));
  return output;
}
