"use strict";
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onDocumentCreated} = require("firebase-functions/v2/firestore");
const {logger} = require("firebase-functions");
const admin = require("firebase-admin");
const {createHash} = require("node:crypto");
const {validId} = require("./character-references");
const {conversationId, messageId, newlyShared, validateText} = require("./chat-utils");
const db = admin.firestore();
const time = () => admin.firestore.FieldValue.serverTimestamp();
const options = {region: "us-central1", timeoutSeconds: 60};

function user(request) {
  if (!request.auth) throw new HttpsError("unauthenticated", "Sign in first.");
  return request.auth.uid;
}

function verifyPeer(uid, peer) {
  if (!validId(peer) || peer === uid) throw new HttpsError("invalid-argument", "Choose a friend.");
}

async function verifyFriends(tx, uid, peers) {
  if (!peers.length) return;
  const invites = db.collection("castInvites");
  const paths = peers.flatMap(peer => [
    invites.doc(uid + "_" + peer), invites.doc(peer + "_" + uid),
  ]);
  const snapshots = await tx.getAll(...paths);
  const accepted = (doc, a, b) => {
    const data = doc.data();
    return data?.status === "accepted" && data.senderUid === a && data.recipientUid === b;
  };
  peers.forEach((peer, i) => {
    if (!accepted(snapshots[2*i], uid, peer) && !accepted(snapshots[2*i+1], peer, uid)) {
      throw new HttpsError("permission-denied", "You can only message or share directly with accepted friends.");
    }
  });
}

function writeMessage(tx, sender, recipient, messageRef, kind, content) {
  const participants = [sender, recipient].sort();
  const id = conversationId(sender, recipient);
  tx.create(messageRef, {
    conversationId: id, participants, senderUid: sender, recipientUid: recipient,
    kind, ...content, createdAt: time(), deliveredAt: null, readAt: null,
  });
  tx.set(db.collection("conversations").doc(id), {
    participants, updatedAt: time(), lastSenderUid: sender, lastMessageId: messageRef.id,
    lastMessageType: kind, lastMessageText: kind === "dream" ? "Shared a dream" : content.text,
  }, {merge: true});
  return id;
}

exports.openChat = onCall(options, async request => {
  const uid = user(request);
  const peer = request.data?.peerUid;
  verifyPeer(uid, peer);
  const id = conversationId(uid, peer);
  const ref = db.collection("conversations").doc(id);
  await db.runTransaction(async tx => {
    await verifyFriends(tx, uid, [peer]);
    const existing = await tx.get(ref);
    if (!existing.exists) {
      tx.create(ref, {participants: [uid, peer].sort(), updatedAt: time(),
        lastMessageType: "", lastMessageText: ""});
    }
  });
  return {conversationId: id};
});

exports.sendChatMessage = onCall(options, async request => {
  const uid = user(request);
  const peer = request.data?.peerUid;
  verifyPeer(uid, peer);
  const text = validateText(request.data?.text);
  const nonce = request.data?.nonce;
  if (!text || typeof nonce !== "string" || !/^[A-Za-z0-9_-]{10,128}$/.test(nonce)) {
    throw new HttpsError("invalid-argument", "Enter a message of up to 2,000 characters.");
  }
  const ref = db.collection("chatMessages").doc(messageId(uid, nonce));
  return db.runTransaction(async tx => {
    await verifyFriends(tx, uid, [peer]);
    const existing = await tx.get(ref);
    if (existing.exists) {
      const data = existing.data();
      if (data.senderUid !== uid || data.recipientUid !== peer || data.text !== text) {
        throw new HttpsError("already-exists", "This message was already submitted.");
      }
      return {conversationId: data.conversationId, messageId: ref.id};
    }
    const id = writeMessage(tx, uid, peer, ref, "text", {text});
    return {conversationId: id, messageId: ref.id};
  });
});

exports.shareDream = onCall({...options, timeoutSeconds: 120}, async request => {
  const uid = user(request);
  const {dreamId, visibility, recipientUids} = request.data || {};
  if (!validId(dreamId) || !["private", "friends", "public"].includes(visibility) ||
      !Array.isArray(recipientUids) || recipientUids.length > 100 ||
      recipientUids.some(peer => !validId(peer) || peer === uid)) {
    throw new HttpsError("invalid-argument", "Invalid dream sharing selection.");
  }
  const recipients = visibility === "friends" ? [...new Set(recipientUids)] : [];
  if (visibility === "friends" && !recipients.length) {
    throw new HttpsError("invalid-argument", "Select at least one friend.");
  }
  const ref = db.collection("dreams").doc(dreamId);
  return db.runTransaction(async tx => {
    const dream = await tx.get(ref);
    const before = dream.data();
    if (!before || before.ownerUid !== uid) throw new HttpsError("permission-denied", "Only the owner can share this dream.");
    if (before.status !== "completed") throw new HttpsError("failed-precondition", "Wait for your dream to finish.");
    await verifyFriends(tx, uid, recipients);
    const added = newlyShared(before, visibility, recipients);
    const updates = {visibility, sharedWith: recipients, chatSharedWith: recipients};
    if (visibility === "public" && (before.visibility !== "public" || !before.publishedAt)) updates.publishedAt = time();
    tx.update(ref, updates);
    for (const peer of added) {
      // Keep the chat message as a pointer only; access is checked when opening the dream.
      writeMessage(tx, uid, peer, db.collection("chatMessages").doc(), "dream", {dreamId});
    }
    return {sentTo: added.length};
  });
});

// Token ownership is server-managed so a device can switch accounts without
// leaving the current FCM registration associated with its previous user.
exports.registerChatDevice = onCall(options, async request => {
  const uid = user(request);
  const token = request.data?.token;
  if (typeof token !== "string" || token.length < 20 || token.length > 4096 || /\s/.test(token)) {
    throw new HttpsError("invalid-argument", "Invalid notification device.");
  }
  const id = createHash("sha256").update(token).digest("hex");
  await db.collection("chatDevices").doc(id).set({uid, token, updatedAt: time()});
  return {registered: true};
});

exports.notifyChatMessage = onDocumentCreated({
  document: "chatMessages/{messageId}", region: "us-central1", retry: false,
}, async event => {
  const message = event.data?.data();
  if (!message || !validId(message.recipientUid)) return;
  const devices = await db.collection("chatDevices").where("uid", "==", message.recipientUid).limit(50).get();
  if (devices.empty) return;
  const tokens = devices.docs.map(doc => doc.data().token);
  const messageId = event.params.messageId;
  try {
    const result = await admin.messaging().sendEachForMulticast({
      tokens,
      notification: {
        title: "Dream Logs",
        body: message.kind === "dream" ? "A friend shared a dream with you." : "You have a new message.",
      },
      data: {type: "chat", conversationId: message.conversationId, recipientUid: message.recipientUid},
      android: {notification: {tag: messageId}},
      apns: {headers: {"apns-collapse-id": messageId}},
    });
    // Only delete a registration if it still belongs to the recipient.
    await Promise.all(result.responses.map(async (response, i) => {
      if (!["messaging/registration-token-not-registered", "messaging/invalid-registration-token"].includes(response.error?.code)) return;
      const ref = devices.docs[i].ref;
      await db.runTransaction(async tx => {
        const current = await tx.get(ref);
        if (current.data()?.uid === message.recipientUid) tx.delete(ref);
      });
    }));
  } catch (error) {
    logger.warn("Chat push notification could not be sent", {messageId, errorCode: error?.code || "unknown"});
    // The inbox message is already committed; push is best effort.
  }
});
