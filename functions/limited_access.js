"use strict";
const {HttpsError} = require("firebase-functions/v2/https");
const {Timestamp} = require("firebase-admin/firestore");
const {createHash} = require("node:crypto");
const digest = (value) => createHash("sha256").update(JSON.stringify(value)).digest("hex");

function check(allowed) {
  if (!allowed) throw new HttpsError("permission-denied", "This selection is unavailable.");
}
const sameSeat = (snapshot, home, joined) =>
  snapshot.data()?.householdId === home &&
  joined instanceof Timestamp &&
  snapshot.data()?.joinedAt?.isEqual(joined);

// A short-lived, read-only preview. No read rule, client cache, permanent invite,
// access to the source record, or ability to grant access to a different domain.
async function limitedAccess(db, uid, input) {
  const {household, action, args} = input;
  const parent = db.doc("households/" + household);
  const grants = parent.collection("restricted");
  const ref = grants.doc(input.id);
  const marker = parent.collection("toolOperations").doc(digest(["selection", input.id]));
  const limit = parent.collection("toolLimits").doc(digest(["selection", uid]));
  check(["handover", "bill"].includes(args.kind));
  const member = (who) => db.collection("householdMemberships").doc(who);
  return db.runTransaction(async (tx) => {
    const [root, actor] = await tx.getAll(parent, member(uid));
    const members = root.data()?.memberUids || [];
    const joined = actor.data()?.joinedAt;
    check(members.includes(uid) && sameSeat(actor, household, joined));
    const now = Date.now();
    const minute = Math.floor(now / 60000);
    const previous = (await tx.get(limit)).data();
    const used = previous?.minute === minute ? previous.used : 0;
    if (action !== "revoke" && used >= 60) {
      throw new HttpsError("resource-exhausted", "Please wait before checking selections again.");
    }
    function count() {
      tx.set(limit, {minute, used: used + 1});
    }
    if (action === "selections") {
      const rows = await tx.get(grants.where("audience", "array-contains", uid).limit(50));
      const previews = [];
      const seats = new Map([[uid, actor]]);
      const other = new Set(
        rows.docs
          .flatMap((row) => row.data().audience)
          .filter((m) => m !== uid && members.includes(m)),
      );
      if (other.size > 0) {
        for (const snapshot of await tx.getAll(...Array.from(other, member))) {
          seats.set(snapshot.id, snapshot);
        }
      }
      for (const row of rows.docs) {
        const item = row.data();
        if (item.expires.toMillis() <= now) {
          continue;
        }
        if (item.kind !== args.kind || item.audience.some((m) => !members.includes(m))) continue;
        const author = seats.get(item.owner);
        const viewer = seats.get(item.viewer);
        if (
          !sameSeat(author, household, item.ownerJoined) ||
          !sameSeat(viewer, household, item.viewerJoined)
        )
          continue;
        previews.push({
          id: row.id,
          owner: item.owner,
          viewer: item.viewer,
          title: item.title,
          expires: item.expires.toMillis(),
        });
      }
      for (const row of rows.docs) if (row.data().expires.toMillis() <= now) tx.delete(row.ref);
      count();
      return {previews};
    }
    const prior = (await tx.get(ref)).data();
    if (action === "revoke") {
      if (!prior) return {applied: false};
      check(prior?.owner === uid && prior.kind === args.kind);
      tx.delete(ref);
      return {applied: true};
    }
    if (action === "preview") {
      check(
        prior?.kind === args.kind && prior.expires.toMillis() > now && prior.audience.includes(uid),
      );
      check(prior.audience.every((m) => members.includes(m)));
      const [author, viewer] = await tx.getAll(member(prior.owner), member(prior.viewer));
      check(
        sameSeat(author, household, prior.ownerJoined) &&
          sameSeat(viewer, household, prior.viewerJoined),
      );
      count();
      return {title: prior.title, body: prior.body, expires: prior.expires.toMillis()};
    }
    check(action === "grant" && args.viewer !== uid && members.includes(args.viewer));
    // Expiry, revocation and member cleanup must never allow a delayed grant
    // replay to recreate the snapshot or extend the original expiry.
    const signature = digest([uid, args.kind, args.viewer, args.days, args.title, args.body]);
    const recorded = (await tx.get(marker)).data();
    if (recorded) {
      check(prior && prior.expires.toMillis() > now && recorded.signature === signature);
      check(sameSeat(actor, household, prior.ownerJoined));
      check(sameSeat(await tx.get(member(args.viewer)), household, prior.viewerJoined));
      return {applied: false};
    }
    check(!prior);
    check(Number.isSafeInteger(args.days) && args.days > 0 && args.days <= 30);
    check(typeof args.title === "string" && args.title.trim() && args.title.length <= 160);
    check(typeof args.body === "string" && args.body.trim() && args.body.length <= 2200);
    const recipient = await tx.get(member(args.viewer));
    const viewerJoined = recipient.data()?.joinedAt;
    check(sameSeat(recipient, household, viewerJoined));
    const expired = new Map();
    for (const person of [uid, args.viewer]) {
      const active = await tx.get(grants.where("audience", "array-contains", person).limit(50));
      check(active.docs.filter((row) => row.data().expires.toMillis() > now).length < 50);
      for (const row of active.docs) {
        if (row.data().expires.toMillis() <= now) expired.set(row.id, row.ref);
      }
    }
    for (const expiredRef of expired.values()) tx.delete(expiredRef);
    count();
    tx.create(marker, {signature, at: Timestamp.fromMillis(now)});
    tx.create(ref, {
      schema: 1,
      kind: args.kind,
      owner: uid,
      viewer: args.viewer,
      ownerJoined: joined,
      viewerJoined,
      title: args.title,
      body: args.body,
      audience: [uid, args.viewer],
      expires: Timestamp.fromMillis(now + args.days * 86400000),
    });
    return {applied: true};
  });
}

async function clearFormerGrants(db, householdId, removed) {
  const parent = db.doc("households/" + householdId);
  for (const uid of removed) {
    const grants = parent.collection("restricted").where("audience", "array-contains", uid);
    for await (const doc of grants.stream()) {
      await db.runTransaction(async (tx) => {
        const [current, pointer] = await tx.getAll(
          doc.ref,
          db.collection("householdMemberships").doc(uid),
        );
        if (!current.exists) return;
        const data = current.data();
        if (
          !sameSeat(pointer, householdId, data.owner === uid ? data.ownerJoined : data.viewerJoined)
        )
          tx.delete(doc.ref);
      });
    }
  }
}
module.exports = {limitedAccess, clearFormerGrants};
