"use strict";

const {createHash} = require("node:crypto");

function conversationId(a, b) {
  return createHash("sha256").update(JSON.stringify([a, b].sort())).digest("hex");
}

function messageId(sender, nonce) {
  return createHash("sha256").update(JSON.stringify([sender, nonce])).digest("hex");
}

function newlyShared(before, visibility, recipients) {
  if (visibility !== "friends") return [];
  const previous = before.visibility === "friends" && Array.isArray(before.chatSharedWith)
    ? new Set(before.chatSharedWith) : new Set();
  return [...new Set(recipients)].filter(uid => !previous.has(uid));
}

function validateText(value) {
  if (typeof value !== "string") return null;
  const text = value.trim();
  return text && text.length <= 2000 ? text : null;
}

module.exports = {conversationId, messageId, newlyShared, validateText};
