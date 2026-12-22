"use strict";
const {onSchedule} = require("firebase-functions/v2/scheduler");
const {defineSecret} = require("firebase-functions/params");
const {logger} = require("firebase-functions");
const admin = require("firebase-admin");
const {createRunwayClient, MODEL, DURATION, RATIO, MAX_FRAME_BYTES} = require("./runway-client");
const {validId} = require("./character-references");
const {settleReservation, refreshProviderCapacity, RUNWAY_CREDITS_PER_MOVIE, RUNWAY_BUFFER,
  RUNWAY_LOW_BALANCE} = require("./wallet-core");

const runwayKey = defineSecret("RUNWAYML_API_SECRET");
const db = admin.firestore();
const bucket = admin.storage().bucket();
const timestamp = () => admin.firestore.FieldValue.serverTimestamp();
const clearLease = () => admin.firestore.FieldValue.delete();
const LEASE = 5 * 60_000;
const TASK_DEADLINE = 2 * 60 * 60_000;

function timeOf(value) { return typeof value?.toMillis === "function" ? value.toMillis() : 0; }
function framePath(data, id) { return "dreams/" + data.ownerUid + "/" + id + "/scene_1.png"; }
function outputPath(data, id) { return "dreams/" + data.ownerUid + "/" + id + "/movie.mp4"; }

// Update only the current claimed state. Never recreate a deleted dream.
async function change(ref, expected, patch, lease) {
  return db.runTransaction(async tx => {
    const current = await tx.get(ref);
    if (!current.exists || current.data().status !== expected ||
        (lease != null && current.data().videoLease !== lease)) return false;
    const d = current.data();
    const settlement = ["completed", "failed"].includes(patch.status) ?
      await settleReservation(tx, db, ref.id, d.ownerUid, patch.status, timestamp, d.tokenCost != null) : {};
    tx.update(ref, {...patch, ...settlement});
    return true;
  });
}

function failed(message) {
  return {status: "failed", error: message, completedAt: timestamp(), videoLease: clearLease()};
}
function friendlyError(error) {
  switch (error?.status) {
    case 401: case 403: return "Video service authentication or access failed. Contact support.";
    case 402: return "Video service is out of credits. Contact support.";
    case 429: return "Video service is busy or has reached its limit. Please try again later.";
    case 400: return "Runway rejected the scene or prompt. Try revising your dream.";
    default: return "Video generation could not finish. Please try again.";
  }
}

async function processDream(doc, client, budget) {
  // The balance was checked this run. Reserve a conservative in-memory portion
  // before any concurrent submissions, never after the paid POST.
  let maySubmit = false;
  if (doc.data().status === "video_ready" && budget.remaining >= RUNWAY_CREDITS_PER_MOVIE) {
    budget.remaining -= RUNWAY_CREDITS_PER_MOVIE;
    maySubmit = true;
  }
  const ref = doc.ref;
  const now = Date.now();
  const lease = now + LEASE;
  const claim = await db.runTransaction(async tx => {
    const fresh = await tx.get(ref);
    if (!fresh.exists) return null;
    const d = fresh.data();
    if (d.type !== "movie" || !validId(d.ownerUid)) return null;
    async function fail(message) {
      const settlement = await settleReservation(tx, db, ref.id, d.ownerUid, "failed", timestamp, d.tokenCost != null);
      tx.update(ref, {...failed(message), ...settlement});
    }
    if (d.status === "processing") {
      if (timeOf(d.startedAt) && now - timeOf(d.startedAt) > 20 * 60_000) {
        await fail("The dream image took too long. Please try again.");
      }
      return null;
    }
    // A crash in the creation request may have incurred a charge. Never automatically
    // submit again if we cannot tell whether Runway accepted that request.
    if (d.status === "video_submitting") {
      if (Number(d.videoLease || 0) < now) await fail("The video submission could not be confirmed. Please try again later.");
      return null;
    }
    if (!["video_ready", "video_rendering"].includes(d.status) || Number(d.videoLease || 0) > now) return null;
    if (!d.movieReservedAt) {
      await fail("Video request was not authorized. Please recreate your dream.");
      return null;
    }
    if (d.status === "video_rendering" && timeOf(d.videoSubmittedAt) &&
        now - timeOf(d.videoSubmittedAt) > TASK_DEADLINE) {
      await fail("Video generation timed out. Please try again later.");
      return null;
    }
    if (d.status === "video_ready" && !maySubmit) {
      if (d.videoWaitingReason !== "capacity") tx.update(ref, {videoWaitingReason: "capacity"});
      return null;
    }
    tx.update(ref, {status: d.status === "video_ready" ? "video_submitting" : "video_rendering",
      videoLease: lease, videoWaitingReason: clearLease()});
    return d;
  });
  if (!claim) return;
  const submitting = claim.status === "video_ready";
  const state = submitting ? "video_submitting" : "video_rendering";
  let stage = submitting ? "submit" : "poll";
  try {
    if (submitting) {
      const file = bucket.file(framePath(claim, doc.id));
      const [metadata] = await file.getMetadata();
      if (!Number.isFinite(Number(metadata.size)) || Number(metadata.size) > MAX_FRAME_BYTES) {
        throw new Error("Invalid frame size");
      }
      const [bytes] = await file.download();
      const taskId = await client.submit(bytes, claim.description);
      // Persist the task ID before polling. A later scheduler invocation resumes it.
      await change(ref, state, {
        status: "video_rendering", videoTaskId: taskId, videoSubmittedAt: timestamp(),
        videoLease: clearLease(), videoModel: MODEL, videoDurationSeconds: DURATION, videoRatio: RATIO,
      }, lease);
      return;
    }
    const task = await client.poll(claim.videoTaskId);
    if (task.status === "SUCCEEDED") {
      stage = "download";
      if (!Array.isArray(task.output) || typeof task.output[0] !== "string") throw new Error("Missing output");
      const bytes = await client.download(task.output[0]);
      stage = "save";
      const path = outputPath(claim, doc.id);
      await bucket.file(path).save(bytes, {
        resumable: false, contentType: "video/mp4", metadata: {cacheControl: "private, max-age=0"},
      });
      await change(ref, state, {
        status: "completed", videoStoragePath: path, completedAt: timestamp(),
        videoLease: clearLease(), videoTaskId: clearLease(),
      }, lease);
    } else if (["FAILED", "CANCELLED", "CANCELED"].includes(task.status)) {
      await change(ref, state, {...failed("Runway could not complete this dream video. Review the dream and try again."), videoTaskId: clearLease()}, lease);
    } else {
      const progress = typeof task.progress === "number" ? Math.max(0, Math.min(1, task.progress)) : null;
      await change(ref, state, {videoLease: clearLease(), ...(progress != null ? {videoProgress: progress} : {})}, lease);
    }
  } catch (error) {
    // Never log signed output URLs, prompts, provider response bodies, or API keys.
    logger.warn("Dream video operation failed", {dreamId: doc.id, stage, providerStatus: error?.status ?? null});
    const permanent = submitting || (stage === "poll" && [400,401,402,403,404].includes(error?.status));
    if (permanent) {
      await change(ref, state, failed(friendlyError(error)), lease);
    } else {
      // Safe to retry polling/download/storage; does not start a new paid generation.
      await change(ref, state, {videoLease: clearLease()}, lease);
    }
  }
}

exports.processDreamVideos = onSchedule({
  schedule: "every 1 minutes", region: "us-central1", timeoutSeconds: 300,
  memory: "1GiB", maxInstances: 1, concurrency: 1, secrets: [runwayKey],
}, async () => {
  const client = createRunwayClient(runwayKey.value());
  let balance = null;
  try { balance = await refreshProviderCapacity(db, client); }
  catch (_) { logger.warn("Could not refresh Runway capacity"); }
  if (balance === null) logger.warn("Runway balance check unavailable; new submissions paused");
  else if (balance < RUNWAY_LOW_BALANCE) logger.warn("Runway credits low", {creditBalance: balance});
  const budget = {remaining: Math.max(0, (balance ?? 0) - RUNWAY_BUFFER)};
  const pending = await db.collection("dreams").where("type", "==", "movie")
    .where("status", "in", ["processing", "video_ready", "video_submitting", "video_rendering"])
    .limit(30).get();
  // Limit simultaneous media downloads to keep memory and provider calls bounded.
  for (let i = 0; i < pending.docs.length; i += 3) {
    const batch = pending.docs.slice(i, i+3);
    const results = await Promise.allSettled(batch.map(doc => processDream(doc, client, budget)));
    results.forEach((result, j) => {
      if (result.status === "rejected") logger.warn("Video worker state update failed", {dreamId: batch[j].id});
    });
  }
});
