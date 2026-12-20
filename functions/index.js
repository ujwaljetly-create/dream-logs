"use strict";
const {onDocumentCreated} = require("firebase-functions/v2/firestore");
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {defineSecret} = require("firebase-functions/params");
const {logger} = require("firebase-functions");
const admin = require("firebase-admin");
admin.initializeApp();
const db = admin.firestore();
const bucket = admin.storage().bucket();
const apiKey = defineSecret("OPENAI_API_KEY");

const {referencesFor, ReferenceError, validId, photoPath, areFriends, imageType, MAX_BYTES} = require("./character-references");

exports.getCharacterPhoto = onCall({
  region: "us-central1", memory: "512MiB", timeoutSeconds: 60,
}, async request => {
  if (!request.auth) throw new HttpsError("unauthenticated", "Sign in first.");
  const {userId, photoId} = request.data || {};
  if (!validId(userId) || !validId(photoId)) {
    throw new HttpsError("invalid-argument", "Invalid photo.");
  }
  const viewer = request.auth.uid;
  if (viewer !== userId && !await areFriends(db, viewer, userId)) {
    throw new HttpsError("permission-denied", "This photo is not available.");
  }
  const photo = await db.collection("users").doc(userId).collection("dreamPhotos").doc(photoId).get();
  if (!photo.exists || (viewer !== userId && photo.data().availableForDreams !== true)) {
    throw new HttpsError("permission-denied", "This photo is not available.");
  }
  try {
    const file = bucket.file(photoPath(userId, photo));
    const [metadata] = await file.getMetadata();
    if (!Number.isFinite(Number(metadata.size)) || Number(metadata.size) > MAX_BYTES) {
      throw new Error("Photo too large");
    }
    const [bytes] = await file.download();
    if (!bytes.length || bytes.length > MAX_BYTES) throw new Error("Invalid photo");
    imageType(bytes);
    return {image: bytes.toString("base64")};
  } catch (error) {
    logger.warn("Character photo unavailable", {message: error.message});
    throw new HttpsError("not-found", "This photo could not be loaded.");
  }
});

exports.generateDreamStory = onDocumentCreated({
  document: "dreams/{dreamId}",
  region: "us-central1",
  timeoutSeconds: 540,
  memory: "1GiB",
  secrets: [apiKey],
  retry: false,
}, async event => {
  if (!event.data) return;
  const ref = event.data.ref;
  const data = event.data.data();
  if (data.status !== "queued" || data.type !== "story") return;
  const claimed = await db.runTransaction(async tx => {
    const fresh = await tx.get(ref);
    if (!fresh.exists || fresh.data().status !== "queued") return false;
    tx.update(ref, {status: "processing", startedAt: admin.firestore.FieldValue.serverTimestamp()});
    return true;
  });
  if (!claimed) return;

  try {
    const owner = data.ownerUid;
    const description = String(data.description || "").slice(0, 1500);
    const style = String(data.style || "Cinematic").slice(0, 40);
    const cast = Array.isArray(data.castIds) ? data.castIds : [];
    const photoIds = Array.isArray(data.photoIds) ? data.photoIds.filter(x => typeof x === 'string').slice(0, 10) : [];
    const {references, characters} = await referencesFor(db, bucket, owner, cast, photoIds, data.referencePhotoIds);
    const prompt = [
      "Create a single visually striking, high-quality " + style + " cinematic dream image.",
      "The dream narrative is: " + description,
      "Treat the narrative as a scene specification. Depict the central action literally even if surreal.",
      "Prioritize all named people, their actions, and their relationships to the setting.",
      characters.length ? "Selected dream cast: " + characters.map((name, i) => (i + 1) + ". " + name).join("; ") : "",
      references.length ? "The supplied photos are identity references. Multiple photos with the same character number depict the SAME person. Preserve each character's identity and do not merge faces or omit them: " +
        references.map((r, i) => "Reference " + (i + 1) + " = character " + r.characterNumber + " (" + r.name + ")").join("; ") :
        "Show the human characters described in the dream prominently.",
      "Strong composition, believable lighting, coherent anatomy, vivid atmosphere, rich visual detail.",
      "No writing, no logos, no watermarks. Output one finished image, not a collage.",
    ].join("\n");
    let response;
    if (references.length) {
      const form = new FormData();
      form.append("model", "gpt-image-1");
      form.append("prompt", prompt);
      form.append("size", "1024x1024");
      for (let i = 0; i < references.length; i++) {
        const r = references[i];
        const extension = r.type === "image/jpeg" ? "jpg" : r.type.split("/")[1];
        form.append("image[]", new Blob([r.bytes], {type: r.type}), "character_" + r.characterNumber + "_" + i + "." + extension);
      }
      response = await fetch("https://api.openai.com/v1/images/edits", {
        method: "POST", headers: {Authorization: "Bearer " + apiKey.value()}, body: form,
      });
    } else {
      response = await fetch("https://api.openai.com/v1/images/generations", {
        method: "POST",
        headers: {Authorization: "Bearer " + apiKey.value(), "Content-Type": "application/json"},
        body: JSON.stringify({model: "gpt-image-1", size: "1024x1024", prompt}),
      });
    }
    if (!response.ok) throw new Error("OpenAI HTTP " + response.status + ": " + (await response.text()).slice(0, 200));
    const json = await response.json();
    const encoded = json.data && json.data[0] && json.data[0].b64_json;
    if (!encoded) throw new Error("No image returned");
    const path = "dreams/" + owner + "/" + event.params.dreamId + "/scene_1.png";
    await bucket.file(path).save(Buffer.from(encoded, "base64"), {contentType: "image/png", resumable: false});
    await ref.update({status: "completed", scenes: [{storagePath: path, caption: description.slice(0, 200)}],
      completedAt: admin.firestore.FieldValue.serverTimestamp()});
  } catch (err) {
    logger.error("Dream generation failed", {dreamId: event.params.dreamId, message: err.message});
    await ref.update({status: "failed", error: err instanceof ReferenceError ? err.message : "Image generation failed. Check backend logs.",
      completedAt: admin.firestore.FieldValue.serverTimestamp()});
  }
});

