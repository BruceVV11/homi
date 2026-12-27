"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {keyOf, pull, writeIntent} = require("./calendar_sync");

const selection = {
  uid: "owner",
  connection: "account",
  calendar: "chosen",
  generation: 1,
  mode: "manage",
};
const event = {
  id: "event01",
  etag: "a",
  summary: "Dinner",
  start: {dateTime: "2026-11-01T01:30:00-04:00", timeZone: "America/New_York"},
  end: {dateTime: "2026-11-01T01:30:00-05:00", timeZone: "America/New_York"},
  recurrence: ["RRULE:FREQ=WEEKLY"],
  description: "private",
};
function fixture() {
  const data = {key: keyOf(selection), revision: 1, enabled: true, token: "prior", rows: new Map()};
  const store = {
    read: async () => ({...data}),
    commit: async (key, rev, next) => {
      if (!data.enabled || rev !== data.revision || key !== data.key) return false;
      Object.assign(data, next);
      data.revision++;
      return true;
    },
    disconnect: async () => Object.assign(data, {enabled: false, token: null, rows: new Map()}),
  };
  return {data, store, run: (readPage) => pull({selection, store, readPage})};
}

test("calendar retains civil days and DST offsets, advances only the final cursor and deduplicates pages", async () => {
  const {run, data} = fixture();
  const day = {id: "holiday", etag: "b", start: {date: "2026-12-25"}, end: {date: "2026-12-26"}};
  await run(async ({pageToken, syncToken}) => {
    assert.equal(syncToken, "prior");
    assert.equal(data.rows.size, 0);
    return pageToken
      ? {items: [event, day], nextSyncToken: "after"}
      : {items: [event], nextPageToken: "page2"};
  });
  assert.equal(data.rows.size, 2);
  assert.deepEqual(data.rows.get(day.id).start, day.start);
  assert.deepEqual(data.rows.get(event.id).end, event.end);
  assert.equal(data.rows.get(event.id).description, undefined);
  assert.equal(data.token, "after");
  await assert.rejects(run(async () => ({items: [], nextPageToken: "loop"})));
  assert.equal(data.token, "after");
});

test("calendar expiration, cancellation and pending edits preserve conflicts and isolate private scope", async () => {
  const {run, data} = fixture();
  data.rows.set(event.id, {...event, pending: true});
  data.rows.set("gone", {id: "gone"});
  await run(async ({syncToken}) => {
    if (syncToken) throw Object.assign(new Error(), {status: 410});
    return {items: [{...event, etag: "other"}], nextSyncToken: "fresh"};
  });
  assert.equal(data.rows.size, 1);
  assert.equal(data.rows.get(event.id).conflict.etag, "other");
  await run(async () => ({items: [{id: event.id, status: "cancelled"}], nextSyncToken: "next"}));
  assert.ok(data.rows.get(event.id).conflict.deleted);
  const edit = {...event, key: data.key, pending: true, confirmed: true};
  assert.equal(writeIntent(selection, edit).ifMatch, "a");
  assert.throws(() => writeIntent({...selection, uid: "other"}, edit));
  assert.throws(() => writeIntent({...selection, mode: "read"}, edit));
  assert.throws(() => writeIntent(selection, {...edit, shared: true}));
  assert.throws(() => writeIntent(selection, {...edit, conflict: event}));
});

test("calendar disconnect or a concurrent edit prevents a late page from restoring private data", async () => {
  const {run, data} = fixture();
  await assert.rejects(
    run(async () => {
      data.revision++;
      return {items: [event], nextSyncToken: "late"};
    }),
  );
  assert.equal(data.token, "prior");
  await run(async () => {
    throw Object.assign(new Error(), {revoked: true});
  });
  assert.equal(data.enabled, false);
  assert.equal(data.rows.size, 0);
  assert.equal(data.token, null);
  await assert.rejects(run(async () => ({items: [event], nextSyncToken: "late"})));
});
