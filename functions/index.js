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
// A single supported model for both text-only generations and reference-photo edits.
const IMAGE_MODEL = "gpt-image-2.6-flare";
const IMAGE_QUALITY = "medium";
const {reservationRef, settleReservation} = require("./wallet-core");
const stamp = () => admin.firestore.FieldValue.serverTimestamp();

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
  const eventData = event.data.data();
  if (eventData.status !== "queued" || !["story", "movie"].includes(eventData.type)) return;
  const claimed = await db.runTransaction(async tx => {
    const fresh = await tx.get(ref);
    if (!fresh.exists || fresh.data().status !== "queued") return null;
    const data = fresh.data();
    const reserved = await tx.get(reservationRef(db, ref.id));
    if (!reserved.exists || reserved.data().state !== "held" || reserved.data().ownerUid !== data.ownerUid ||
        reserved.data().type !== data.type || reserved.data().amount !== data.tokenCost) {
      // Old clients cannot bypass the token wallet even during a rules rollout.
      tx.update(ref, {status: "failed", error: "Update Dream Logs to reserve Dream Tokens before generating.",
        completedAt: stamp()});
      return null;
    }
    tx.update(ref, {status: "processing", startedAt: stamp()});
    return data;
  });
  if (!claimed) return;
  const data = claimed;
  const movie = data.type === "movie";

  let stage = "loading_character_references";
  let referenceCount = 0;
  let providerStatus;
  let providerCode;
  let providerType;
  let providerParam;
  let providerRequestId;
  try {
    const owner = data.ownerUid;
    const description = String(data.description || "").slice(0, 1500);
    const style = String(data.style || "Cinematic").slice(0, 40);
    const cast = Array.isArray(data.castIds) ? data.castIds : [];
    const photoIds = Array.isArray(data.photoIds) ? data.photoIds.filter(x => typeof x === 'string').slice(0, 10) : [];
    const {references, characters} = await referencesFor(db, bucket, owner, cast, photoIds, data.referencePhotoIds);
    referenceCount = references.length;
    stage = "requesting_openai_image";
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
      movie ? "Compose a clear opening frame for a five-second film. Keep the main cast visible, with room for movement." : "",
      "No writing, no logos, no watermarks. Output one finished image, not a collage.",
    ].join("\n");
    let response;
    if (references.length) {
      const form = new FormData();
      form.append("model", IMAGE_MODEL);
      form.append("quality", IMAGE_QUALITY);
      form.append("output_format", "png");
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
        body: JSON.stringify({model: IMAGE_MODEL, quality: IMAGE_QUALITY, output_format: "png", size: "1024x1024", prompt}),
      });
    }
    providerStatus = response.status;
    providerRequestId = response.headers.get("x-request-id") || undefined;
    if (!response.ok) {
      // Keep the provider's diagnostic identifiers, not its raw response body.
      // Error bodies may contain private inputs or API key fragments.
      const body = await response.json().catch(() => ({}));
      const details = body?.error || {};
      const safeIdentifier = value => typeof value === "string" && /^[a-zA-Z0-9_.\[\]-]{1,100}$/.test(value)
        ? value : undefined;
      providerCode = safeIdentifier(details.code);
      providerType = safeIdentifier(details.type);
      providerParam = safeIdentifier(details.param);
      throw new Error("OpenAI HTTP " + response.status + (providerCode ? " (" + providerCode + ")" : ""));
    }
    stage = "reading_openai_response";
    const json = await response.json();
    const encoded = json.data && json.data[0] && json.data[0].b64_json;
    if (!encoded) throw new Error("No image returned");
    const path = "dreams/" + owner + "/" + event.params.dreamId + "/scene_1.png";
    stage = "saving_generated_image";
    await bucket.file(path).save(Buffer.from(encoded, "base64"), {contentType: "image/png", resumable: false});
    stage = "updating_dream_record";
    await db.runTransaction(async tx => {
      const fresh = await tx.get(ref);
      if (!fresh.exists || fresh.data().status !== "processing") return;
      const settlement = movie ? {} : await settleReservation(tx, db, ref.id, owner, "completed", stamp, true);
      tx.update(ref, {status: movie ? "video_ready" : "completed",
        scenes: [{storagePath: path, caption: description.slice(0, 200)}],
        ...(movie ? {} : {completedAt: stamp()}), ...settlement});
    });
  } catch (err) {
    // Firebase Logger reserves "message"; use distinct fields for diagnostics.
    logger.error("Dream generation failed", {
      dreamId: event.params.dreamId,
      stage,
      referenceCount,
      imageModel: IMAGE_MODEL,
      imageQuality: IMAGE_QUALITY,
      errorName: err?.name || "Error",
      errorCode: err?.code ?? null,
      errorMessage: String(err?.message || "Unknown error").slice(0, 400),
      providerStatus: providerStatus ?? null,
      providerCode: providerCode ?? null,
      providerType: providerType ?? null,
      providerParam: providerParam ?? null,
      providerRequestId: providerRequestId ?? null,
    });
    let userError = "Image generation failed. Please try again.";
    if (err instanceof ReferenceError) {
      userError = err.message;
    } else if (stage === "loading_character_references") {
      userError = "Could not retrieve the selected character photos. Check your photo selection and try again.";
    } else if (providerStatus === 401 || providerStatus === 403) {
      userError = "Image generation service authentication or access failed. Contact support.";
    } else if (providerStatus === 429) {
      userError = "Image generation service quota or rate limit reached. Please try again later.";
    } else if (providerStatus === 400) {
      userError = "The image generation service rejected this request. Review the dream description and reference photos.";
    } else if (stage === "saving_generated_image" || stage === "updating_dream_record") {
      userError = "The generated image could not be saved. Please contact support.";
    }
    await db.runTransaction(async tx => {
      const fresh = await tx.get(ref);
      if (fresh.exists && fresh.data().status === "processing") {
        const settlement = await settleReservation(tx, db, ref.id, fresh.data().ownerUid, "failed", stamp, true);
        tx.update(ref, {status: "failed", error: userError, completedAt: stamp(), ...settlement});
      }
    });
  }
});



// Social messaging and dream sharing callable functions.
Object.assign(exports, require("./chat"));

// Durable Runway rendering worker. Its key is separate from image generation.
Object.assign(exports, require("./dream-video"));

// Metered generation admission and wallet reconciliation.
Object.assign(exports, require("./wallet"));
