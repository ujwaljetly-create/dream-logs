"use strict";

const MAX_REFERENCES = 16;
const MAX_BYTES = 10 * 1024 * 1024;

class ReferenceError extends Error {}

function validId(value) {
  return typeof value === "string" && value.length > 0 &&
    value.length <= 128 && !value.includes("/") && value !== "." && value !== "..";
}

function isAcceptedInvite(doc, sender, recipient) {
  if (!doc.exists) return false;
  const invite = doc.data();
  return invite.status === "accepted" && invite.senderUid === sender &&
    invite.recipientUid === recipient;
}

async function areFriends(db, a, b) {
  const invites = db.collection("castInvites");
  const [sent, received] = await Promise.all([
    invites.doc(a + "_" + b).get(), invites.doc(b + "_" + a).get(),
  ]);
  return isAcceptedInvite(sent, a, b) || isAcceptedInvite(received, b, a);
}

// A missing override means defaults, not every photo shared with friends.
function choosePhotos(docs, override, friend) {
  const permitted = docs.filter(d => !friend || d.data().availableForDreams === true);
  if (override === undefined) return permitted.filter(d => d.data().isDefault === true);
  if (!Array.isArray(override) || !override.length ||
      override.length > MAX_REFERENCES || !override.every(validId)) {
    throw new ReferenceError("Invalid reference photo selection.");
  }
  const unique = [...new Set(override)];
  const chosen = unique.map(id => permitted.find(d => d.id === id));
  if (chosen.some(d => !d)) {
    throw new ReferenceError("A selected character photo is no longer available. Choose another photo and try again.");
  }
  return chosen;
}

function photoPath(uid, doc) {
  const path = doc.data().storagePath;
  const base = "users/" + uid + "/dreamPhotos/" + doc.id;
  // Supports both new extensionless and legacy extension-bearing uploads.
  if (typeof path !== "string" ||
      !(path === base || (path.startsWith(base + ".") && !path.slice(base.length).includes("/")))) {
    throw new ReferenceError("A character photo has an invalid storage path.");
  }
  return path;
}

function imageType(bytes) {
  if (bytes.length >= 8 && bytes.subarray(0, 8).equals(Buffer.from([137,80,78,71,13,10,26,10]))) return "image/png";
  if (bytes.length >= 3 && bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255) return "image/jpeg";
  if (bytes.length >= 12 && bytes.toString("ascii", 0, 4) === "RIFF" && bytes.toString("ascii", 8, 12) === "WEBP") return "image/webp";
  throw new ReferenceError("A character photo is not a supported JPEG, PNG or WebP image.");
}

async function referencesFor(db, bucket, owner, castIds, photoIds, overrides) {
  const result = [];
  const characters = [];
  const modern = overrides !== undefined;
  if (modern && (!overrides || typeof overrides !== "object" || Array.isArray(overrides))) {
    throw new ReferenceError("Invalid character reference selection.");
  }
  // Old clients did not require Me to be selected. New clients honor the cast.
  const ids = [...new Set(modern ? castIds : [owner, ...castIds])];
  if (ids.length > 30 || !ids.every(validId)) throw new ReferenceError("Invalid dream cast.");
  if (modern && Object.keys(overrides).some(id => !ids.includes(id) || id.startsWith("persona:"))) {
    throw new ReferenceError("Invalid character reference selection.");
  }

  async function append(path, name, characterNumber) {
    if (result.length >= MAX_REFERENCES) {
      throw new ReferenceError("Use at most 16 reference photos across the dream cast. Choose fewer photos and try again.");
    }
    const file = bucket.file(path);
    const [metadata] = await file.getMetadata();
    if (!Number.isFinite(Number(metadata.size)) || Number(metadata.size) > MAX_BYTES) {
      throw new ReferenceError("A character photo exceeds 10 MB.");
    }
    const [bytes] = await file.download();
    if (!bytes.length || bytes.length > MAX_BYTES) throw new ReferenceError("A character photo is empty or too large.");
    result.push({bytes, type: imageType(bytes), name, characterNumber});
  }

  for (const uid of ids) {
    if (uid.startsWith("persona:")) {
      const personaId = uid.slice("persona:".length);
      if (!validId(personaId)) throw new ReferenceError("Invalid cast character.");
      const persona = await db.collection("users").doc(owner).collection("personas").doc(personaId).get();
      if (!persona.exists) throw new ReferenceError("A selected cast character no longer exists.");
      const data = persona.data();
      const name = String(data.name || "Character").slice(0, 100);
      characters.push(name);
      // Legacy manual cast entries contain Storage download URLs.
      const prefix = "users/" + owner + "/personas/" + personaId + "/";
      for (const value of (Array.isArray(data.photoUrls) ? data.photoUrls.slice(0, 1) : [])) {
        let path;
        try {
          const url = new URL(value);
          if (url.hostname !== "firebasestorage.googleapis.com") continue;
          const parts = url.pathname.match(/^\/v0\/b\/([^/]+)\/o\/(.+)$/);
          if (!parts || decodeURIComponent(parts[1]) !== bucket.name) continue;
          path = decodeURIComponent(parts[2]);
        } catch (_) { continue; }
        if (path.startsWith(prefix) && !path.slice(prefix.length).includes("/")) {
          await append(path, name, characters.length);
        }
      }
      continue;
    }
    const friend = uid !== owner;
    if (friend && !await areFriends(db, owner, uid)) {
      throw new ReferenceError("A selected friend is no longer in your cast.");
    }
    const user = db.collection("users").doc(uid);
    const profile = await user.get();
    const name = String(profile.data()?.displayName || (friend ? "Friend" : "Dreamer")).slice(0, 100);
    characters.push(name);
    const library = user.collection("dreamPhotos");
    const docs = (friend
      ? await library.where("availableForDreams", "==", true).get()
      : await library.get()).docs;
    const override = modern && Object.hasOwn(overrides, uid) ? overrides[uid] :
      !modern && !friend && photoIds.length ? photoIds : undefined;
    let chosen = choosePhotos(docs, override, friend);
    // Preserve existing legacy jobs when their albums predate the default flag.
    if (!modern && override === undefined && chosen.length === 0) {
      chosen = docs.filter(d => d.data().availableForDreams === true).slice(0, 1);
    }
    for (const doc of chosen) await append(photoPath(uid, doc), name, characters.length);
  }
  return {references: result, characters};
}

module.exports = {referencesFor, choosePhotos, photoPath, areFriends, validId, imageType, MAX_BYTES, ReferenceError};
