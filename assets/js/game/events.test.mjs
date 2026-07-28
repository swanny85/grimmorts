import assert from "node:assert/strict";
import test from "node:test";

import {FrameEventDeduper} from "./events.ts";

test("fans frame events once across replayed delta and join wrappers", () => {
  const events = new FrameEventDeduper();
  const damage = {type: "damage", source_id: 10, target_id: 20, amount: 14};

  assert.deepEqual(
    events.consume({server_tick: 42, events: [damage]}, 0),
    [{...damage, server_tick: 42}],
  );
  assert.deepEqual(
    events.consume({snapshot: {server_tick: 42, events: [damage]}}, 0),
    [],
  );
  assert.deepEqual(
    events.consume(
      {
        server_tick: 44,
        events: [
          {
            type: "quest_objective",
            event_key: "quest:character-1:first_steps",
            server_tick: 43,
          },
        ],
      },
      0,
    ),
    [
      {
        type: "quest_objective",
        event_key: "quest:character-1:first_steps",
        server_tick: 43,
      },
    ],
  );
});

test("bounded event history eventually permits an expired identity", () => {
  const events = new FrameEventDeduper(2);
  const frame = event => ({server_tick: event.tick, events: [event]});

  assert.equal(events.consume(frame({id: "a", tick: 1}), 0).length, 1);
  assert.equal(events.consume(frame({id: "b", tick: 2}), 0).length, 1);
  assert.equal(events.consume(frame({id: "c", tick: 3}), 0).length, 1);
  assert.equal(events.consume(frame({id: "a", tick: 1}), 0).length, 1);
});
