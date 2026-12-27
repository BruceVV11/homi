"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {validateDraft, usagePlan, generateDraft} = require("./assistant_policy");

test("assistant rejects commands, malformed dishes, unknown features and excess context", () => {
  const response = {action: "shopping", title: "Weekly", items: ["Milk"]};
  assert.equal(validateDraft("assistant", response).requiresConfirmation, true);
  for (const bad of [
    {...response, command: "write"},
    {...response, action: "pay"},
    {...response, items: [{}]},
    {...response, items: Array(50).fill("x")},
  ]) {
    assert.throws(() => validateDraft("assistant", bad));
  }
  assert.throws(() => validateDraft("cooking", {action: "recipe", title: "Dinner", items: []}));
  assert.throws(() => validateDraft("health", response));
});
test("projected paid plan expires and an absent adapter cannot spend", async () => {
  assert.equal(usagePlan({plan: "duo", state: "active", validUntil: 5000}, 1000), "duo");
  assert.equal(usagePlan({plan: "duo", state: "active", validUntil: 5000}, 5001), "free");
  await assert.rejects(generateDraft({}), /not eligible/);
});
