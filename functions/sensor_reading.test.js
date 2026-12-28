"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {projectReading} = require("./sensor_reading");

test("read-only sensor adapter rejects revoked, stale, duplicate and wrong-unit observations", () => {
  const selection = {
    owner: "a",
    enabled: true,
    mode: "read",
    connection: "source",
    sensor: "meter",
    expires: 200,
    maxAgeMs: 40,
    kind: "electricity",
  };
  const sample = {sensor: "meter", connection: "source", unit: "kWh", value: 20, at: 90};
  const read = (extra) => projectReading({uid: "a", now: 100, selection, sample, ...extra});
  const first = read({sample: {...sample, commands: ["irrelevant"], location: "private"}});
  assert.deepEqual(first, {...sample, kind: "electricity"});
  assert.equal(read({previous: first}), null);
  for (const change of [
    {uid: "b"},
    {now: 200},
    {selection: {...selection, enabled: false}},
    {selection: {...selection, mode: "write"}},
    {sample: {...sample, unit: "kL"}},
    {sample: {...sample, sensor: "other"}},
    {sample: {...sample, at: 59}},
    {sample: {...sample, value: Infinity}},
  ])
    assert.throws(() => read(change), /unavailable/);
});
