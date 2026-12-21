"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {conversationId, messageId, newlyShared, validateText} = require("./chat-utils");

test("one conversation for either direction, with collision-resistant identifiers", () => {
  assert.equal(conversationId("alice", "bob"), conversationId("bob", "alice"));
  assert.notEqual(conversationId("a_b", "c"), conversationId("a", "b_c"));
  assert.notEqual(conversationId("alice", "bob"), conversationId("alice", "charlie"));
});
test("message retry identity is scoped to sender", () => {
  assert.equal(messageId("alice", "nonce"), messageId("alice", "nonce"));
  assert.notEqual(messageId("alice", "nonce"), messageId("bob", "nonce"));
});
test("only newly selected friends get a chat notification; legacy shares can be sent once", () => {
  assert.deepEqual(newlyShared({visibility: "friends", sharedWith: ["bob"]}, "friends", ["bob"]), ["bob"]);
  assert.deepEqual(newlyShared({visibility: "friends", chatSharedWith: ["bob"]}, "friends", ["bob", "bob", "carol"]), ["carol"]);
  assert.deepEqual(newlyShared({visibility: "friends", chatSharedWith: ["bob"]}, "friends", ["bob"]), []);
  assert.deepEqual(newlyShared({visibility: "friends", chatSharedWith: ["bob"]}, "private", ["bob"]), []);
  assert.deepEqual(newlyShared({visibility: "public", chatSharedWith: []}, "friends", ["bob"]), ["bob"]);
});
test("text must be nonempty and at most 2000 characters", () => {
  assert.equal(validateText(" hi "), "hi");
  assert.equal(validateText("  "), null);
  assert.equal(validateText(null), null);
  assert.equal(validateText("x".repeat(2001)), null);
  assert.equal(validateText("x".repeat(2000)).length, 2000);
});
