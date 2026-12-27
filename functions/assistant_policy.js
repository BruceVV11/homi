"use strict";
// Server-side adapter boundary. No default vendor, credentials or public endpoint.
// Providers receive a user-reviewed excerpt, never a Firestore handle.
const {createHash} = require("node:crypto");
const {grantsPaidAccess, effectivePlayState} = require("./billing_policy");
const features = Object.freeze({
  assistant: ["shopping", "task", "event", "recipe", "list"],
  cooking: ["recipe"],
  receipt: ["shopping"],
  label: ["shopping"],
  timetable: ["event"],
  saved: ["saved"],
  project: ["task"],
});
function check(ok) {
  if (!ok) throw new Error("Request not eligible");
}
function bounded(value, length = 120) {
  check(typeof value === "string" && value.trim().length > 0 && value.length <= length);
  return value.trim();
}
function units(n) {
  check(Number.isSafeInteger(n) && n >= 0);
  return n;
}
function validateDraft(feature, response) {
  check(Object.hasOwn(features, feature) && response && typeof response === "object");
  check(
    Object.keys(response).every((k) => ["action", "title", "items", "instructions"].includes(k)),
  );
  check(features[feature].includes(response.action));
  const {action, title, items = [], instructions} = response;
  check(Array.isArray(items) && items.length <= 40);
  const draft = {
    action,
    title: bounded(title),
    items: items.map((i) => bounded(i)),
    requiresConfirmation: true,
  };
  if (action === "recipe") {
    check(items.length > 0);
    draft.instructions = bounded(instructions, 3000);
  } else check(instructions === undefined);
  if (action === "shopping") check(items.length > 0);
  return draft;
}
function usagePlan(entitlement, now) {
  if (!entitlement || !entitlement.validUntil) return "free";
  const state = effectivePlayState(entitlement.state, entitlement.validUntil, now);
  return grantsPaidAccess(state) && ["personal", "duo", "household"].includes(entitlement.plan)
    ? entitlement.plan
    : "free";
}
const digest = (s) => createHash("sha256").update(s).digest("hex");

// Costs are integer micro-units in one operator-defined billing currency.
// The per-request ceiling must cover the adapter's hard token and output caps.
// If delivery or billing is ambiguous keep the full reservation; never retry
// a potentially billed request. Replays with the same ID cannot call twice.
async function generateDraft({db, auth, app, provider, request, now = Date.now()}) {
  check(auth?.token?.email_verified === true && app && provider?.id && request?.consent === true);
  const uid = bounded(auth.uid, 128);
  const {feature} = request;
  check(Object.hasOwn(features, feature));
  const input = bounded(request.excerpt, 4000);
  const key = digest(uid + "|" + bounded(request.id, 100));
  const month = new Date(now).toISOString().slice(0, 7);
  const config = db.doc("aiPolicy/active");
  const operation = db.doc("aiOperations/" + key);
  const reservation = await db.runTransaction(async (tx) => {
    const [settings, prior, account] = await tx.getAll(
      config,
      operation,
      db.doc("entitlements/" + uid),
    );
    const p = settings.data();
    check(
      p?.enabled === true && p.provider === provider.id && p.eligible === true && !prior.exists,
    );
    const cost = units(p.ceilings?.[feature]);
    check(cost > 0);
    const coverage = account.data();
    const plan = usagePlan(coverage, now);
    const budgets = [
      ["global", p.monthlyBudget],
      ["user-" + digest(uid), p.allowances?.[plan]],
      ["feature-" + feature, p.monthlyBudget],
    ];
    if (plan === "household") {
      const home = bounded(coverage.householdId, 128);
      const [pointer, root] = await tx.getAll(
        db.doc("householdMemberships/" + uid),
        db.doc("households/" + home),
      );
      check(pointer.data()?.householdId === home && root.data()?.memberUids?.includes(uid));
      budgets.push(["home-" + digest(home), p.householdCap]);
    }
    const refs = budgets.map(([id]) => db.doc("aiUsage/" + month + "-" + id));
    const counters = await tx.getAll(...refs);
    const minute = Math.floor(now / 60000);
    for (const [i, snap] of counters.entries()) {
      const prev = snap.data() || {};
      const next = units(prev.spent ?? 0) + cost;
      check(next <= units(budgets[i][1]));
      const rate = prev.minute === minute ? units(prev.rate) + 1 : 1;
      if (i === 1) check(rate <= units(p.requestsPerMinute));
      tx.set(refs[i], {spent: next, requests: units(prev.requests ?? 0) + 1, minute, rate});
    }
    tx.create(operation, {feature, month, ceiling: cost, state: "reserved", at: now});
    return {cost, refs};
  });
  try {
    const output = await provider.draft({
      feature,
      input,
      maxCost: reservation.cost,
      signal: AbortSignal.timeout(15000),
    });
    const result = validateDraft(feature, output?.draft);
    const actual = units(output.cost ?? reservation.cost);
    check(actual <= reservation.cost);
    await db.runTransaction(async (tx) => {
      const [op, ...counters] = await tx.getAll(operation, ...reservation.refs);
      check(op.data().state === "reserved");
      for (const [i, snap] of counters.entries()) {
        tx.update(reservation.refs[i], {
          spent: units(snap.data().spent - reservation.cost + actual),
        });
      }
      tx.update(operation, {state: "measured", actual});
    });
    return result;
  } catch (_) {
    throw new Error("Assistant unavailable. Continue manually.");
  }
}
module.exports = {validateDraft, usagePlan, generateDraft};
