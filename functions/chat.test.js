"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const {createHash} = require("node:crypto");
const utils = require("./chat-utils");

function harness() {
  const records = new Map();
  let counter = 0;
  let now = 0;
  const snapshot = ref => ({exists: records.has(ref.path), data: () => records.get(ref.path), ref});
  const db = {
    collection: collection => ({doc: (id = "auto" + ++counter) => ({id, path: collection + "/" + id})}),
    runTransaction: async fn => {
      const writes = [];
      const tx = {
        get: async ref => snapshot(ref),
        getAll: async (...refs) => refs.map(snapshot),
        create: (ref, data) => writes.push(() => {
          if (records.has(ref.path)) throw Error("already exists");
          records.set(ref.path, data);
        }),
        set: (ref, data) => writes.push(() => records.set(ref.path, {...records.get(ref.path), ...data})),
        update: (ref, data) => writes.push(() => records.set(ref.path, {...records.get(ref.path), ...data})),
      };
      const result = await fn(tx);
      for (const write of writes) write();
      return result;
    },
  };
  const firestore = () => db;
  firestore.FieldValue = {serverTimestamp: () => ++now};
  class HttpsError extends Error { constructor(code, message) { super(message); this.code = code; } }
  const modules = {
    "firebase-functions/v2/https": {onCall: (_, handler) => handler, HttpsError},
    "firebase-functions/v2/firestore": {onDocumentCreated: (_, handler) => handler},
    "firebase-functions": {logger: {warn() {}}},
    "firebase-admin": {firestore},
    "node:crypto": {createHash},
    "./character-references": require("./character-references"),
    "./chat-utils": utils,
  };
  const exports = {};
  const source = fs.readFileSync(require.resolve("./chat"), "utf8");
  vm.runInNewContext(source, {exports, require: name => modules[name]});
  const invite = (senderUid, recipientUid, status = "accepted") =>
    records.set("castInvites/" + senderUid + "_" + recipientUid, {senderUid, recipientUid, status});
  const messages = () => [...records.entries()].filter(([key]) => key.startsWith("chatMessages/")).map(([,v]) => v);
  const dream = (ownerUid = "alice", status = "completed") =>
    records.set("dreams/dream1", {ownerUid, status, visibility: "private"});
  const share = (uid, visibility, recipientUids) =>
    exports.shareDream({auth: {uid}, data: {dreamId: "dream1", visibility, recipientUids}});
  return {records, exports, invite, messages, dream, share};
}

test("share is atomic, deduplicated, and grants access only to accepted friends", async () => {
  const h = harness();
  h.dream(); h.invite("bob", "alice"); h.invite("alice", "carol");
  await assert.rejects(h.share("alice", "friends", ["bob", "unknown"]), {code:"permission-denied"});
  assert.equal(h.messages().length, 0);
  assert.equal(h.records.get("dreams/dream1").visibility, "private");
  const first = await h.share("alice", "friends", ["bob","bob","carol"]);
  assert.equal(first.sentTo, 2);
  assert.equal(h.messages().length, 2);
  assert.equal(h.messages()[0].dreamId, "dream1");
  assert.equal(h.messages()[0].text, undefined);
  assert.equal(h.messages()[0].recipientUid, "bob");
  assert.equal(h.messages()[0].conversationId, utils.conversationId("alice", "bob"));
  assert.equal((await h.share("alice", "friends", ["bob", "carol"])).sentTo, 0);
  assert.equal(h.messages().length, 2);
  await h.share("alice", "private", []);
  assert.equal(h.records.get("dreams/dream1").sharedWith.length, 0);
  assert.equal((await h.share("alice", "friends", ["bob"])).sentTo, 1);
});

test("public republishing has a new version, saving public settings does not", async () => {
  const h = harness(); h.dream();
  await h.share("alice", "public", []);
  const published = h.records.get("dreams/dream1").publishedAt;
  assert.ok(published);
  await h.share("alice", "public", []);
  assert.equal(h.records.get("dreams/dream1").publishedAt, published);
  await h.share("alice", "private", []);
  await h.share("alice", "public", []);
  assert.ok(h.records.get("dreams/dream1").publishedAt > published);
  assert.equal(h.messages().length, 0);
});

test("other users cannot share a dream and incomplete dreams cannot be shared", async () => {
  const h = harness(); h.dream();
  await assert.rejects(h.share("bob", "public", []), {code:"permission-denied"});
  h.dream("alice", "queued");
  await assert.rejects(h.share("alice", "public", []), {code:"failed-precondition"});
});

test("message sending requires accepted friendship and is retry-safe", async () => {
  const h = harness();
  const data = {peerUid:"bob", text:"hello", nonce:"a0123456789"};
  const send = () => h.exports.sendChatMessage({auth:{uid:"alice"}, data});
  await assert.rejects(send(), {code:"permission-denied"});
  h.invite("bob", "alice");
  const first = await send();
  const second = await send();
  assert.equal(first.messageId, second.messageId);
  assert.equal(h.messages().length, 1);
  assert.equal(h.messages()[0].readAt, null);
  assert.equal(h.messages()[0].deliveredAt, null);
  assert.equal(h.messages()[0].text, "hello");
  await assert.rejects(h.exports.sendChatMessage({auth:{uid:"alice"}, data:{...data, text:"different"}}), {code:"already-exists"});
});
