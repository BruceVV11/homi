"use strict";
const {test, after} = require("node:test");
const assert = require("node:assert/strict");
const {initializeApp, deleteApp} = require("firebase-admin/app");
const {getFirestore} = require("firebase-admin/firestore");
const {mutate} = require("./household_tools");
const {randomUUID} = require("node:crypto");
assert.match(process.env.FIRESTORE_EMULATOR_HOST || "", /^(127\.0\.0\.1|localhost):\d+$/);
const app = initializeApp({projectId: "demo-homi"});
const db = getFirestore(app);
after(async () => {
  await db.terminate();
  await deleteApp(app);
});
test("two shoppers, retries, stale revisions, partial deliveries and revocation", async () => {
  const household = randomUUID();
  const root = db.doc("households/" + household);
  await root.set({memberUids: ["alice", "bob", "c"], ownerUid: "alice"});
  for (const uid of ["alice", "bob", "c"])
    await db.doc("householdMemberships/" + uid).set({householdId: household});
  const listId = randomUUID();
  const change = (uid, action, revision, args = {}, operation = randomUUID()) =>
    mutate(db, uid, {id: listId, action, revision, household, args, operation});
  const line = {
    id: "milk",
    name: "Milk",
    category: "Dairy",
    amount: 3000,
    unit: "litre",
    note: "",
    barcode: "",
    pack: "",
    state: "open",
    assignee: "",
    bought: 0,
    received: 0,
    replacement: "",
  };
  const list = {kind: "list", title: "Weekly", fields: {lines: [line]}};
  await assert.rejects(change("eve", "save", 0, list));
  await assert.rejects(change("alice", "save", 0, {...list, kind: "bill"}));
  await change("alice", "save", 0, list);
  const claims = await Promise.allSettled(
    ["bob", "c"].map((uid) => change(uid, "claim", 1, {line: "milk", value: uid})),
  );
  assert.equal(claims.filter((x) => x.status === "fulfilled").length, 1);
  const read = async () =>
    (await root.collection("tools").doc(listId).get()).data().fields.lines[0];
  const winner = (await read()).assignee;
  const loser = winner === "c" ? "bob" : "c";
  await assert.rejects(change(loser, "buy", 2, {line: "milk", amount: 1}));
  await change(winner, "buy", 2, {line: "milk", amount: 2000});
  assert.equal((await root.collection("tools").get()).size, 1);
  await assert.rejects(change(winner, "save", 3, list));
  const delivery = {line: "milk", amount: 1000, area: "Fridge", expiry: ""};
  await assert.rejects(change(winner, "receive", 3, {...delivery, amount: 3000}));
  const receive = () => change("bob", "receive", 3, delivery, "delivery");
  const results = await Promise.all([receive(), receive()]);
  assert.equal(results.filter((r) => r.applied).length, 1);
  await change("alice", "receive", 4, delivery);
  const lot = (await root.collection("tools").where("kind", "==", "stock").get()).docs[0];
  assert.equal(lot.data().fields.milli, 2000);
  assert.equal((await read()).received, 2000);
  const adjust = (delta) =>
    mutate(db, "bob", {
      id: lot.id,
      action: "adjust",
      household,
      revision: 2,
      args: {delta},
      operation: randomUUID(),
    });
  await assert.rejects(adjust(-2500));
  const race = await Promise.allSettled([adjust(-500), adjust(-500)]);
  assert.equal(race.filter((r) => r.status === "fulfilled").length, 1);
  assert.equal((await lot.ref.get()).data().fields.milli, 1500);
  const meal = randomUUID();
  const cook = (amount) =>
    mutate(db, "alice", {
      id: meal,
      action: "consume",
      revision: 0,
      household,
      args: {lots: [{id: lot.id, amount, revision: 3}]},
      operation: randomUUID(),
    });
  await assert.rejects(cook(2000));
  assert.equal((await cook(500)).applied, true);
  assert.equal((await cook(500)).applied, false);
  await assert.rejects(cook(750));
  assert.equal((await lot.ref.get()).data().fields.milli, 1000);
  await db.doc("householdMemberships/bob").delete();
  await assert.rejects(receive());
});

test("shared receipt groups duplicate rows, rolls back invalid lines and blocks household replay", async () => {
  const household = randomUUID();
  const root = db.doc("households/" + household);
  await root.set({memberUids: ["a", "b"], ownerUid: "a"});
  for (const uid of ["a", "b"])
    await db.doc("householdMemberships/" + uid).set({householdId: household});
  const id = randomUUID();
  const line = {
    id: "milk",
    name: "Milk",
    category: "Dairy",
    amount: 4000,
    unit: "litre",
    note: "",
    barcode: "",
    pack: "",
    state: "open",
    assignee: "",
    bought: 0,
    received: 0,
    replacement: "",
  };
  const change = (uid, action, revision, args) =>
    mutate(db, uid, {household, id, operation: randomUUID(), action, revision, args});
  await change("a", "save", 0, {kind: "list", title: "Shop", fields: {lines: [line]}});
  const item = {line: "milk", amount: 1000, area: "Fridge", expiry: ""};
  const receipt = "receipt-" + "a".repeat(64);
  const args = {receipt, items: [item, item]};
  await assert.rejects(
    change("a", "receipt", 1, {receipt, items: [item, {...item, line: "missing"}]}),
  );
  assert.equal((await root.collection("tools").get()).size, 1);
  const results = await Promise.allSettled(
    ["a", "b"].map((uid) => change(uid, "receipt", 1, args)),
  );
  assert.equal(results.filter((r) => r.status === "fulfilled").length, 1);
  const winner = results[0].status === "fulfilled" ? "a" : "b";
  assert.equal((await change(winner, "receipt", 2, args)).applied, false);
  await assert.rejects(change(winner, "receipt", 2, {receipt, items: [item]}));
  const result = (await root.collection("tools").doc(id).get()).data().fields.lines[0];
  assert.equal(result.bought, 2000);
  assert.equal(result.received, 2000);
  const lot = (await root.collection("tools").where("kind", "==", "stock").get()).docs[0];
  assert.equal(lot.data().fields.milli, 2000);
  assert.equal(JSON.stringify(lot.data()).includes(receipt), false);
});

test("selected preview denies other members, expired grants and leave/rejoin", async () => {
  const {Timestamp} = require("firebase-admin/firestore");
  const household = randomUUID();
  const group = db.doc("households/" + household);
  const members = ["person1", "person2", "person3"];
  await group.set({memberUids: members});
  for (const uid of members)
    await db
      .doc("householdMemberships/" + uid)
      .set({householdId: household, joinedAt: Timestamp.fromMillis(1)});
  let id = randomUUID();
  const request = (uid, action) =>
    mutate(db, uid, {
      household,
      action,
      id,
      operation: randomUUID(),
      revision: 0,
      args: {kind: "bill", viewer: "person2", days: 1, title: "Utilities", body: "One occurrence"},
    });
  await request("person1", "grant");
  assert.equal((await request("person1", "grant")).applied, false);
  assert.equal((await request("person2", "selections")).previews.length, 1);
  assert.equal((await request("person2", "preview")).title, "Utilities");
  assert.equal((await request("person3", "selections")).previews.length, 0);
  await assert.rejects(request("person3", "preview"));
  await assert.rejects(request("person2", "revoke"));
  await request("person1", "revoke");
  await assert.rejects(request("person2", "preview"));
  await assert.rejects(request("person1", "grant"));
  id = randomUUID();
  await request("person1", "grant");
  await db.doc("householdMemberships/person2").update({joinedAt: Timestamp.fromMillis(5)});
  await assert.rejects(request("person2", "preview"));
  await request("person1", "revoke");
  id = randomUUID();
  await request("person1", "grant");
  await group
    .collection("restricted")
    .doc(id)
    .update({expires: Timestamp.fromMillis(1)});
  await assert.rejects(request("person2", "preview"));
  assert.deepEqual((await request("person2", "selections")).previews, []);
  assert.equal((await group.collection("restricted").doc(id).get()).exists, false);
  await assert.rejects(request("person1", "grant"));
});

test("removal clears former access, preserves a later grant and updates existing tasks", async () => {
  const {Timestamp} = require("firebase-admin/firestore");
  const {onHouseholdTaskMembershipChanged} = require("./household_task_membership_sync");
  const household = randomUUID();
  const root = db.doc("households/" + household);
  const members = ["grantAuthor", "grantViewer"];
  await root.set({memberUids: members, ownerUid: members[0]});
  const viewer = db.doc("householdMemberships/" + members[1]);
  for (const uid of members) {
    await db.doc("householdMemberships/" + uid).set({householdId: household, joinedAt: Timestamp.fromMillis(1)});
  }
  const grant = (id) => mutate(db, members[0], {
    household, action: "grant", id, revision: 0, operation: randomUUID(),
    args: {kind: "handover", viewer: members[1], days: 1, title: "Trip", body: "Water plants"},
  });
  const old = root.collection("restricted").doc(randomUUID());
  const next = root.collection("restricted").doc(randomUUID());
  await grant(old.id);
  const task = root.collection("sharedTasks").doc("task");
  await task.set({memberUids: members, audienceVersion: 1, assigneeUid: members[1]});
  const before = await root.get();
  await root.update({memberUids: [members[0]]});
  const after = await root.get();
  const removed = () => onHouseholdTaskMembershipChanged.run({
    params: {householdId: household}, data: {before, after},
  });
  await viewer.delete();
  await removed();
  assert.equal((await old.get()).exists, false);
  assert.deepEqual((await task.get()).data().memberUids, [members[0]]);
  assert.equal((await task.get()).data().assigneeUid, null);
  await root.update({memberUids: members});
  await viewer.set({householdId: household, joinedAt: Timestamp.fromMillis(2)});
  await assert.rejects(grant(old.id));
  await grant(next.id);
  await task.update({memberUids: members, assigneeUid: members[1]});
  await removed();
  assert.equal((await next.get()).exists, true);
  assert.equal((await task.get()).data().assigneeUid, members[1]);
});

test("household deletion removes all six collections across batches and tolerates retries", async () => {
  const {onHomiHouseholdDeletedDataCleanup} = require("./household_data_cleanup");
  const root = db.doc("households/" + randomUUID());
  const keep = db.doc("households/" + randomUUID() + "/restricted/other");
  await keep.set({test: true});
  const names = ["data", "sharedTasks", "tools", "toolOperations", "toolLimits", "restricted"];
  const batch = db.batch();
  for (const name of names) batch.set(root.collection(name).doc("one"), {test: true});
  for (let i = 0; i < 400; i++) batch.set(root.collection("tools").doc(String(i)), {test: true});
  await batch.commit();
  const remove = () => onHomiHouseholdDeletedDataCleanup.run({params: {householdId: root.id}});
  await remove();
  await remove();
  for (const name of names) assert.equal((await root.collection(name).limit(1).get()).empty, true);
  assert.equal((await keep.get()).exists, true);
});

test("provider switch, concurrent budget, per-user quota, failure, no plaintext logs", async () => {
  const {generateDraft} = require("./assistant_policy");
  let calls = 0;
  const provider = {
    id: "test-only",
    draft: async () => {
      calls++;
      return {cost: 2, draft: {action: "shopping", title: "Weekly", items: ["Milk"]}};
    },
  };
  const request = (id, uid = "buyer") =>
    generateDraft({
      db,
      provider,
      auth: {uid, token: {email_verified: true}},
      app: {appId: "test"},
      request: {id, feature: "assistant", consent: true, excerpt: "private input"},
    });
  const config = db.doc("aiPolicy/active");
  const settings = {
    enabled: false,
    eligible: true,
    provider: provider.id,
    ceilings: {assistant: 3},
    monthlyBudget: 5,
    allowances: {free: 3},
    requestsPerMinute: 1,
  };
  await config.set(settings);
  await assert.rejects(request("off"));
  assert.equal(calls, 0);
  await config.update({enabled: true});
  const results = await Promise.allSettled([request("one"), request("two")]);
  assert.equal(results.filter((r) => r.status === "fulfilled").length, 1);
  assert.equal(calls, 1);
  await assert.rejects(request("one"));
  provider.draft = async () => {
    throw new Error("private input");
  };
  await assert.rejects(request("failure", "other"), /Continue manually/);
  await assert.rejects(request("global", "third"), /not eligible/);
  for (const group of ["aiUsage", "aiOperations"]) {
    const docs = await db.collection(group).get();
    assert.equal(JSON.stringify(docs.docs.map((d) => d.data())).includes("private input"), false);
  }
});

test("household AI allowance is shared and a stale membership cannot reserve usage", async () => {
  const {generateDraft} = require("./assistant_policy");
  const home = randomUUID();
  const now = Date.UTC(2026, 0, 10);
  const members = ["budget1", "budget2"];
  await db.doc("households/" + home).set({memberUids: members});
  for (const uid of members) {
    await db.doc("householdMemberships/" + uid).set({householdId: home});
    await db.doc("entitlements/" + uid).set({
      householdId: home,
      plan: "household",
      state: "active",
      validUntil: now + 10000,
    });
  }
  await db.doc("aiPolicy/active").set({
    enabled: true,
    eligible: true,
    provider: "test-only",
    ceilings: {assistant: 3},
    monthlyBudget: 30,
    householdCap: 3,
    allowances: {household: 10},
    requestsPerMinute: 3,
  });
  let calls = 0;
  const ask = (uid) =>
    generateDraft({
      db,
      now,
      auth: {uid, token: {email_verified: true}},
      app: {appId: "test"},
      request: {id: randomUUID(), consent: true, excerpt: "Test", feature: "assistant"},
      provider: {
        id: "test-only",
        draft: async () => {
          calls++;
          return {cost: 3, draft: {action: "task", title: "Test"}};
        },
      },
    });
  const results = await Promise.allSettled(members.map(ask));
  assert.equal(results.filter((r) => r.status === "fulfilled").length, 1);
  await db.doc("aiPolicy/active").update({householdCap: 10});
  await db.doc("householdMemberships/budget1").delete();
  await assert.rejects(ask("budget1"), /not eligible/);
  assert.equal(calls, 1);
});
