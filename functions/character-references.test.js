"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {referencesFor, choosePhotos, photoPath, ReferenceError} = require("./character-references");

function doc(id, data) { return {id, exists: !!data, data: () => data}; }
const photo = (uid, id, defaults, share) => doc(id, {
  storagePath: "users/" + uid + "/dreamPhotos/" + id,
  isDefault: defaults, availableForDreams: share,
});
const me = [photo("me", "privateDefault", true, false), photo("me", "default2", true, true), photo("me", "alternate", false, false)];
const friend = [photo("friend", "approvedDefault", true, true), photo("friend", "approvedAlternate", false, true), photo("friend", "privateDefault", true, false)];

function fixture({accepted = true, reverse = false, photos = {me, friend}} = {}) {
  const requests = [];
  const invite = {[reverse ? "friend_me" : "me_friend"]: {
    senderUid: reverse ? "friend" : "me",
    recipientUid: reverse ? "me" : "friend",
    status: accepted ? "accepted" : "pending",
  }};
  const db = {collection(name) {
    if (name === "castInvites") return {doc: id => ({get: async () => doc(id, invite[id])})};
    assert.equal(name, "users");
    return {doc: uid => ({
      get: async () => doc(uid, {displayName: uid}),
      collection: name => {
        assert.equal(name, "dreamPhotos");
        const docs = photos[uid] || [];
        return {
          get: async () => ({docs}),
          where: (key, op, value) => ({get: async () => ({
            docs: docs.filter(d => d.data()[key] === value),
          })}),
        };
      },
    })};
  }};
  const bucket = {file(path) {
    requests.push(path);
    return {
      getMetadata: async () => [{size: "3"}],
      download: async () => [Buffer.from([255, 216, 255])],
    };
  }};
  return {db, bucket, requests};
}

test("all defaults for owner, only approved defaults for friends", async () => {
  const {db, bucket, requests} = fixture();
  const result = await referencesFor(db, bucket, "me", ["me", "friend"], [], {});
  assert.deepEqual(requests, ["users/me/dreamPhotos/privateDefault",
    "users/me/dreamPhotos/default2", "users/friend/dreamPhotos/approvedDefault"]);
  assert.deepEqual(result.references.map(r => r.characterNumber), [1, 1, 2]);
});

test("overrides replace defaults independently and reverse invites work", async () => {
  const {db, bucket, requests} = fixture({reverse: true});
  await referencesFor(db, bucket, "me", ["me", "friend"], [], {
    me: ["alternate"], friend: ["approvedAlternate"],
  });
  assert.deepEqual(requests, ["users/me/dreamPhotos/alternate", "users/friend/dreamPhotos/approvedAlternate"]);
});

test("no owner reference for a new dream without Me", async () => {
  const {db, bucket, requests} = fixture();
  await referencesFor(db, bucket, "me", ["friend"], [], {});
  assert.deepEqual(requests, ["users/friend/dreamPhotos/approvedDefault"]);
});

test("private and deleted friend overrides are rejected", async () => {
  for (const id of ["privateDefault", "removed"]) {
    const {db, bucket, requests} = fixture();
    await assert.rejects(referencesFor(db, bucket, "me", ["friend"], [], {friend: [id]}), ReferenceError);
    assert.deepEqual(requests, []);
  }
});

test("non-accepted friend cannot supply references", async () => {
  const {db, bucket, requests} = fixture({accepted: false});
  await assert.rejects(referencesFor(db, bucket, "me", ["friend"], [], {}), ReferenceError);
  assert.deepEqual(requests, []);
});

test("no defaults does not select arbitrary approved photos", () => {
  assert.deepEqual(choosePhotos([friend[1]], undefined, true), []);
});

test("legacy extension path is supported, another owner's photo is rejected", () => {
  assert.equal(photoPath("me", doc("old", {storagePath: "users/me/dreamPhotos/old.jpg"})), "users/me/dreamPhotos/old.jpg");
  assert.throws(() => photoPath("me", doc("old", {storagePath: "users/friend/dreamPhotos/old.jpg"})), ReferenceError);
});

test("overrides for people not in the dream are rejected", async () => {
  const {db, bucket} = fixture();
  await assert.rejects(referencesFor(db, bucket, "me", ["me"], [], {friend: ["approvedDefault"]}), ReferenceError);
});

test("too many reference photos fail explicitly", async () => {
  const {db, bucket} = fixture({photos: {me: Array.from({length: 17}, (_, i) => photo("me", "p" + i, true, false))}});
  await assert.rejects(referencesFor(db, bucket, "me", ["me"], [], {}), /at most 16/);
});
