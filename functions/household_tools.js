"use strict";
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {getFirestore, FieldValue} = require("firebase-admin/firestore");
const {createHash} = require("node:crypto");
const {isDeepStrictEqual} = require("node:util");

const units = [
  "item",
  "loaf",
  "bottle",
  "carton",
  "pack",
  "bag",
  "roll",
  "egg",
  "kilogram",
  "gram",
  "litre",
  "millilitre",
];
const hash = (x) => createHash("sha256").update(JSON.stringify(x)).digest("hex");
const requireThat = (ok, code = "invalid-argument") => {
  if (!ok)
    throw new HttpsError(
      code,
      "Check the household, permissions and latest record before retrying.",
    );
};
function string(x, n = 120, empty = true) {
  requireThat(typeof x === "string" && x.length <= n && (empty || x.trim().length));
  return x;
}
function id(x) {
  requireThat(typeof x === "string" && /^[a-zA-Z0-9-]{1,96}$/.test(x));
  return x;
}
function integer(x, max = 999999999, min = 0) {
  requireThat(Number.isSafeInteger(x) && x >= min && x <= max);
  return x;
}
function date(x, optional = false) {
  string(x, 30, optional);
  if (optional && !x) return "";
  requireThat(
    /^\d{4}-\d\d-\d\d(T\d\d:\d\d:\d\d(\.\d{3})?)?$/.test(x) &&
      Number.isFinite(Date.parse(x)) &&
      new Date(x).toISOString().slice(0, 10) === x.slice(0, 10),
  );
  return x;
}
const ownerOnly = (old, uid, home) =>
  requireThat(!old || old.author === uid || home.ownerUid === uid, "permission-denied");

function save(args, old, uid, home) {
  const {kind, fields: f} = args;
  requireThat(f && typeof f === "object" && (!old || old.kind === kind));
  const member = (value) => {
    requireThat(value === "" || home.memberUids.includes(value));
    return value;
  };
  if (kind === "list") {
    const prev = old?.fields;
    const lines = [];
    const seen = new Set();
    const assignee = member(f.assignee || "");
    if ((prev?.assignee || "") !== assignee && assignee !== uid) ownerOnly(old, uid, home);
    if (
      prev?.assignee &&
      prev.assignee !== uid &&
      assignee !== prev.assignee &&
      home.memberUids.includes(prev.assignee)
    )
      ownerOnly(old, uid, home);
    requireThat(Array.isArray(f.lines) && f.lines.length <= 100);
    for (const l of f.lines) {
      id(l.id);
      requireThat(!seen.has(l.id) && units.includes(l.unit));
      seen.add(l.id);
      const was = prev?.lines.find((x) => x.id === l.id);
      const next = {
        id: l.id,
        name: string(l.name, 120, false),
        amount: integer(l.amount, 999999999, 1),
        unit: l.unit,
        category: string(l.category, 80),
        note: string(l.note, 400),
        pack: string(l.pack, 60),
        barcode: string(l.barcode, 14),
        bought: was?.bought || 0,
        received: was?.received || 0,
        assignee: was?.assignee || "",
        state: was?.state || "open",
        replacement: was?.replacement || "",
      };
      requireThat(isDeepStrictEqual(l, next));
      if (was && (was.bought || (was.assignee && was.assignee !== uid)))
        requireThat(isDeepStrictEqual(was, next));
      lines.push(next);
    }
    for (const was of prev?.lines || [])
      if (!seen.has(was.id)) requireThat(!was.bought && !was.assignee);
    requireThat(!f.archived || lines.every((l) => l.received === l.bought));
    return {lines, assignee, archived: f.archived === true, store: string(f.store ?? "", 80)};
  }
  ownerOnly(old, uid, home);
  if (kind === "event") {
    requireThat(["Once", "Daily", "Weekly", "Monthly", "Yearly"].includes(f.frequency));
    return {
      date: date(f.date),
      frequency: f.frequency,
      allDay: f.allDay === true,
      notes: string(f.notes ?? "", 800),
      place: string(f.place ?? "", 160),
    };
  }
  if (kind === "notice") {
    const choices = string(f.choices ?? "", 300);
    if (old) requireThat(choices === old.fields.choices);
    return {
      notes: string(f.notes ?? "", 1200),
      date: date(f.date ?? "", true),
      pinned: f.pinned === true,
      choices,
      responses: old?.fields.responses || [],
    };
  }
  if (kind === "saved")
    return {
      store: string(f.store ?? "", 120),
      price: string(f.price, 18, false),
      currency: string(f.currency, 3, false),
      observed: date(f.observed),
      date: date(f.date ?? "", true),
      notes: string(f.notes ?? "", 400),
    };
  throw new HttpsError("invalid-argument", "Only approved household record types can be shared.");
}

// A receipt carries only reviewed amounts for existing list lines. Never send
// or persist OCR text, payment data, the order reference or a private bill.
async function receiveLines(tx, tools, list, items, uid, home, updatedAt, fromReceipt) {
  requireThat(list.kind === "list" && !list.fields.archived);
  requireThat(Array.isArray(items) && items.length > 0 && items.length <= 100);
  const batches = new Map();
  for (const item of items) {
    const line = list.fields.lines.find((l) => l.id === item.line);
    requireThat(line, "not-found");
    const amount = integer(item.amount, line.amount - line.received, 1);
    const received = line.received + amount;
    if (received > line.bought) {
      const responsible = [line.assignee, list.fields.assignee].find((a) =>
        home.memberUids.includes(a),
      );
      requireThat(fromReceipt && ["open", "trolley"].includes(line.state));
      requireThat(!responsible || responsible === uid, "permission-denied");
      line.bought = received;
      line.assignee = uid;
      line.state = "open";
    }
    line.received = received;
    const area = string(item.area, 80, false).trim();
    const expiry = date(item.expiry, true);
    const title = line.replacement || line.name;
    const key = hash([
      line.barcode || title.trim().toLowerCase(),
      line.unit,
      line.pack.toLowerCase(),
      area.toLowerCase(),
      expiry,
    ]);
    const total = integer((batches.get(key)?.total || 0) + amount);
    batches.set(key, {line, title, total, area, expiry});
  }
  // Read every distinct lot before writing, including when a till splits a
  // single product over several rows. Concurrent receipts retry atomically.
  const snapshots = await tx.getAll(
    ...Array.from(batches.keys(), (key) => tools.doc("lot-" + key)),
  );
  for (const snapshot of snapshots) {
    const {line, title, total, area, expiry} = batches.get(snapshot.id.slice(4));
    const previous = snapshot.data();
    requireThat(!previous || previous.kind === "stock");
    const milli = integer((previous?.fields.milli || 0) + total);
    tx.set(snapshot.ref, {
      id: snapshot.id,
      kind: "stock",
      schema: 1,
      title,
      author: uid,
      updatedAt,
      revision: (previous?.revision || 0) + 1,
      fields: {
        milli,
        quantity: milli / 1000,
        unit: line.unit,
        category: line.category,
        pack: line.pack,
        barcode: line.barcode,
        area,
        expiryDate: expiry,
        status: "okay",
      },
    });
  }
}

async function mutate(db, uid, input) {
  requireThat(input && typeof input === "object");
  const {household, action, revision, operation, args} = input;
  id(household);
  id(input.id);
  id(operation);
  integer(revision);
  requireThat(args && Buffer.byteLength(JSON.stringify(args)) <= 96000);
  if (["selections", "preview", "grant", "revoke"].includes(action)) {
    return require("./limited_access").limitedAccess(db, uid, input);
  }
  const parent = db.collection("households").doc(household);
  const tools = parent.collection("tools");
  const ref = tools.doc(input.id);
  // A meal is a single act even if its retry arrives with a different key.
  if (action === "receipt") requireThat(/^receipt-[a-f0-9]{64}$/.test(args.receipt));
  const key =
    action === "receipt"
      ? ["receipt", args.receipt]
      : action === "consume"
        ? [uid, "cook", input.id]
        : [uid, operation];
  const log = parent.collection("toolOperations").doc(hash(key));
  const budget = parent.collection("toolLimits").doc(hash(uid));
  return db.runTransaction(async (tx) => {
    const [pointer, root, existing, already, limit] = await tx.getAll(
      db.collection("householdMemberships").doc(uid),
      parent,
      ref,
      log,
      budget,
    );
    const home = root.data();
    requireThat(
      pointer.data()?.householdId === household && home?.memberUids?.includes(uid),
      "permission-denied",
    );
    const signature = hash(
      action === "consume"
        ? [input.id, args]
        : action === "receipt"
          ? [uid, input.id, args]
          : input,
    );
    if (already.exists) {
      requireThat(already.data().signature === signature, "already-exists");
      return {applied: false};
    }
    const old = existing.data();
    requireThat(revision === (old?.revision ?? 0), "aborted");
    const minute = Math.floor(Date.now() / 60000);
    const used = limit.data()?.minute === minute ? limit.data().used : 0;
    requireThat(used < 60, "resource-exhausted");
    const update = {revision: revision + 1, updatedAt: FieldValue.serverTimestamp()};
    if (action === "consume") {
      requireThat(
        !old && Array.isArray(args.lots) && args.lots.length > 0 && args.lots.length <= 40,
      );
      const keys = args.lots.map((row) => id(row.id));
      requireThat(new Set(keys).size === keys.length);
      const lots = await tx.getAll(...keys.map((k) => tools.doc(k)));
      for (const [i, lot] of lots.entries()) {
        const stock = lot.data();
        requireThat(stock?.kind === "stock" && stock.revision === args.lots[i].revision, "aborted");
        const milli = integer(stock.fields.milli - integer(args.lots[i].amount, 999999999, 1));
        tx.update(lot.ref, {
          revision: stock.revision + 1,
          updatedAt: update.updatedAt,
          fields: {
            ...stock.fields,
            milli,
            quantity: milli / 1000,
            status: milli ? "okay" : "needToBuy",
          },
        });
      }
    } else if (action === "save") {
      requireThat(!input.id.startsWith("lot-") && /^[a-f0-9-]{36}$/.test(input.id));
      const fields = save(args, old, uid, home);
      tx.set(ref, {
        ...update,
        kind: args.kind,
        fields,
        id: ref.id,
        title: string(args.title, 160, false),
        author: old?.author || uid,
        schema: 1,
      });
    } else {
      requireThat(old, "not-found");
      const f = old.fields;
      if (action === "delete") {
        ownerOnly(old, uid, home);
        requireThat(old.kind !== "stock" && !(f.lines || []).some((l) => l.bought !== l.received));
        tx.delete(ref);
      } else if (action === "receipt" || action === "receive") {
        const receipt = action === "receipt";
        await receiveLines(
          tx,
          tools,
          old,
          receipt ? args.items : [args],
          uid,
          home,
          update.updatedAt,
          receipt,
        );
        tx.update(ref, {...update, fields: f});
      } else if (action === "respond") {
        requireThat(
          old.kind === "notice" && (!f.date || Date.parse(f.date) + 86400000 > Date.now()),
        );
        const choice = string(args.choice, 80, false);
        requireThat(
          f.choices
            ? f.choices
                .split(",")
                .map((s) => s.trim())
                .includes(choice)
            : choice === "Seen",
        );
        f.responses = f.responses.filter((r) => r.uid !== uid && home.memberUids.includes(r.uid));
        f.responses.push({uid, choice});
        tx.update(ref, {...update, fields: f});
      } else if (action === "adjust") {
        requireThat(old.kind === "stock");
        const milli = integer(f.milli + integer(args.delta, 999999999, -999999999));
        tx.update(ref, {
          ...update,
          fields: {...f, milli, quantity: milli / 1000, status: milli ? "okay" : "needToBuy"},
        });
      } else {
        requireThat(old.kind === "list" && !f.archived);
        const l = f.lines.find((x) => x.id === args.line);
        requireThat(l, "not-found");
        const responsible = [l.assignee, f.assignee].find((a) => a && home.memberUids.includes(a));
        if (action === "claim") {
          requireThat(!args.value || home.memberUids.includes(args.value));
          if ((responsible && responsible !== uid) || (args.value && args.value !== uid))
            ownerOnly(old, uid, home);
          // A simultaneous second claim cannot displace a current shopper.
          if (
            l.assignee &&
            l.assignee !== uid &&
            args.value === uid &&
            home.memberUids.includes(l.assignee)
          )
            requireThat(false, "aborted");
          l.assignee = args.value || "";
        } else {
          requireThat(!responsible || responsible === uid, "permission-denied");
          if (action === "buy" || action === "substitute") {
            requireThat(["open", "trolley"].includes(l.state));
            if (action === "substitute") {
              requireThat(l.bought === 0);
              l.replacement = string(args.value, 120, false);
              l.barcode = "";
            }
            l.bought += integer(args.amount, l.amount - l.bought, 1);
            l.assignee = uid;
          } else {
            requireThat(
              ["open", "unavailable", "cancelled", "trolley"].includes(action) &&
                l.bought < l.amount,
            );
            l.state = action;
          }
        }
        tx.update(ref, {...update, fields: f});
      }
    }
    tx.set(budget, {minute, used: used + 1});
    tx.create(log, {signature, at: FieldValue.serverTimestamp()});
    return {applied: true};
  });
}

const changeHouseholdTools = onCall(
  {enforceAppCheck: true, maxInstances: 3, timeoutSeconds: 20},
  async (request) => {
    requireThat(request.auth?.token?.email_verified === true, "permission-denied");
    return mutate(getFirestore(), request.auth.uid, request.data);
  },
);
module.exports = {changeHouseholdTools, mutate};
