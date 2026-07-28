import assert from "node:assert/strict";
import test from "node:test";

import {
  resolveSelectedHireling,
  selectableHirelings,
} from "./hirelings.ts";

const hirelings = [
  {id: "sentinel", status: "active"},
  {id: "mender", status: "grace"},
  {id: "dismissed", status: "dismissed"},
];

test("hireling tactics includes active and grace contracts", () => {
  assert.deepEqual(
    selectableHirelings(hirelings).map(hireling => hireling.id),
    ["sentinel", "mender"],
  );
});

test("hireling tactics preserves an explicit selection and falls back safely", () => {
  assert.equal(resolveSelectedHireling(hirelings, "mender")?.id, "mender");
  assert.equal(resolveSelectedHireling(hirelings, "dismissed")?.id, "sentinel");
  assert.equal(resolveSelectedHireling(hirelings, null)?.id, "sentinel");
  assert.equal(resolveSelectedHireling([], "mender"), null);
});
