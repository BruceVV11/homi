"use strict";

// No callable or vendor credentials. The adapter supplies a server-selected,
// private calendar, a page reader and a store with a compare-and-swap commit.
// Tokens belong to a single connection, calendar and set of query parameters.
function check(condition) {
  if (!condition) throw new Error("Calendar selection or response unavailable");
}

function keyOf(selection) {
  const {uid, connection, calendar, generation} = selection;
  check(
    [uid, connection, calendar].every(
      (s) => typeof s === "string" && s.length > 0 && s.length <= 1024,
    ),
  );
  check(Number.isSafeInteger(generation) && generation > 0);
  check(["read", "manage"].includes(selection.mode));
  return JSON.stringify([uid, connection, calendar, generation, selection.mode]);
}

function time(value) {
  if (value.date && !value.dateTime) {
    check(
      /^\d{4}-\d\d-\d\d$/.test(value.date) &&
        Number.isFinite(Date.parse(value.date)) &&
        new Date(value.date).toISOString().slice(0, 10) === value.date,
    );
    return {date: value.date};
  }
  // Require an unambiguous instant. Preserve the IANA zone for recurrence
  // across daylight saving transitions, and keep all-day dates as civil days.
  check(
    !value.date &&
      /T.*(?:Z|[+-]\d\d:\d\d)$/.test(value.dateTime) &&
      Number.isFinite(Date.parse(value.dateTime)),
  );
  if (value.timeZone) new Intl.DateTimeFormat("en", {timeZone: value.timeZone});
  return {dateTime: value.dateTime, ...(value.timeZone && {timeZone: value.timeZone})};
}

function projection(event) {
  const {id, etag} = event;
  check(typeof id === "string" && id.length > 0 && id.length <= 1024);
  if (event.status === "cancelled") return {id, deleted: true};
  check(typeof etag === "string" && etag.length > 0);
  const start = time(event.start);
  const end = time(event.end);
  check(Boolean(start.date) === Boolean(end.date));
  check(Date.parse(start.date || start.dateTime) < Date.parse(end.date || end.dateTime));
  const recurrence = event.recurrence || [];
  check(
    Array.isArray(recurrence) &&
      recurrence.length <= 100 &&
      recurrence.every((line) => typeof line === "string" && line.length <= 1024),
  );
  const row = {id, etag, start, end, recurrence, title: String(event.summary || "").slice(0, 160)};
  if (event.recurringEventId) {
    check(typeof event.recurringEventId === "string");
    row.series = event.recurringEventId;
    row.original = time(event.originalStartTime);
  }
  return row;
}

// A full resync replaces only the external mirror. An edit with an old ETag
// stays separate for review, even if the server cancelled the event.
function reconcile(before, changes, full) {
  const result = new Map(full ? [] : before);
  if (full) {
    for (const [id, row] of before) {
      if (row.pending && !changes.has(id)) result.set(id, {...row, conflict: {id, deleted: true}});
    }
  }
  for (const [id, incoming] of changes) {
    const local = before.get(id);
    if (local?.pending) {
      result.set(
        id,
        local.etag === incoming.etag && !incoming.deleted ? local : {...local, conflict: incoming},
      );
    } else if (incoming.deleted) {
      result.delete(id);
    } else {
      result.set(id, incoming);
    }
  }
  return result;
}

async function pull({selection, store, readPage}) {
  const key = keyOf(selection);
  const before = await store.read(key);
  check(before.key === key && before.enabled && before.rows instanceof Map);
  let token = before.token;
  for (;;) {
    const changes = new Map();
    const pages = new Set();
    let page;
    try {
      do {
        check(!pages.has(page) && pages.size < 100);
        pages.add(page);
        const response = await readPage({
          calendar: selection.calendar,
          syncToken: token,
          pageToken: page,
        });
        check(Array.isArray(response.items));
        for (const event of response.items) {
          const row = projection(event);
          changes.set(row.id, row);
          check(changes.size <= 5000);
        }
        page = response.nextPageToken;
        if (!page) {
          check(typeof response.nextSyncToken === "string" && response.nextSyncToken.length > 0);
          const rows = reconcile(before.rows, changes, !token);
          check(rows.size <= 5000);
          // Reject concurrent edits, changed scopes and disconnects in the
          // same transaction that advances the cursor. Never partially apply.
          check(await store.commit(key, before.revision, {rows, token: response.nextSyncToken}));
          return {updated: changes.size, full: !token};
        }
      } while (page);
    } catch (error) {
      if (error.status === 410 && token) {
        token = undefined;
        continue;
      }
      if (error.revoked === true || error.status === 401) {
        await store.disconnect(key);
        return {revoked: true};
      }
      throw error;
    }
  }
}

function writeIntent(selection, row) {
  check(selection.mode === "manage" && keyOf(selection) === row.key);
  check(row.pending && !row.conflict && row.confirmed && !row.shared && row.id);
  if (row.create) {
    check(!row.etag && /^[0-9a-v]{5,1024}$/.test(row.id));
    return {operation: "create", id: row.id};
  }
  check(row.etag && typeof row.etag === "string");
  return {operation: row.deleted ? "delete" : "update", id: row.id, ifMatch: row.etag};
}
module.exports = {keyOf, pull, writeIntent};
