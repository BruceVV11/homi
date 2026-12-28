"use strict";

// Internal adapter contract only. Credentials, raw device metadata, URLs,
// actions and home coordinates never cross this boundary. A projection is
// for review only and cannot mutate a meter reading or actuate equipment.
const allowed = new Map([
  ["electricity", ["kWh", "Wh", "MWh", "units"]],
  ["water", ["kL", "L", "m³", "units"]],
  ["solar", ["W", "kW", "kWh"]],
  ["battery", ["%"]],
]);

function projectReading({selection, sample, uid, now, previous}) {
  if (
    !selection ||
    !sample ||
    selection.owner !== uid ||
    !uid ||
    selection.enabled !== true ||
    selection.mode !== "read" ||
    !selection.connection ||
    selection.connection !== sample.connection ||
    !selection.sensor ||
    selection.sensor !== sample.sensor ||
    !Number.isSafeInteger(selection.expires) ||
    !Number.isSafeInteger(now) ||
    selection.expires <= now ||
    !Number.isSafeInteger(selection.maxAgeMs) ||
    selection.maxAgeMs <= 0 ||
    !Number.isSafeInteger(sample.at) ||
    sample.at > now ||
    now - sample.at > selection.maxAgeMs ||
    !allowed.get(selection.kind)?.includes(sample.unit) ||
    !Number.isFinite(sample.value) ||
    sample.value < 0 ||
    (selection.kind === "battery" && sample.value > 100)
  ) {
    throw new Error("Reading unavailable");
  }
  if (
    previous?.sensor === sample.sensor &&
    previous.connection === sample.connection &&
    previous.at >= sample.at
  )
    return null;
  return {
    connection: selection.connection,
    sensor: selection.sensor,
    kind: selection.kind,
    unit: sample.unit,
    value: sample.value,
    at: sample.at,
  };
}

module.exports = {projectReading};
