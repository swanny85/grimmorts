import assert from "node:assert/strict";
import test from "node:test";

import {normalizePartyId, partyChatTopic} from "./chat.ts";

test("builds only UUID-backed authenticated party chat topics", () => {
  const partyId = "6E39A635-7A5F-4E43-9BF3-B36631D1F759";

  assert.equal(
    normalizePartyId(partyId),
    "6e39a635-7a5f-4e43-9bf3-b36631d1f759",
  );
  assert.equal(
    partyChatTopic(partyId),
    "chat:group:6e39a635-7a5f-4e43-9bf3-b36631d1f759",
  );
  assert.equal(partyChatTopic("../realm"), null);
  assert.equal(partyChatTopic(null), null);
});
