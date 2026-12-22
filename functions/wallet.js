"use strict";
const {onCall, HttpsError} = require("firebase-functions/v2/https");
const {onSchedule} = require("firebase-functions/v2/scheduler");
const {logger} = require("firebase-functions");
const admin = require("firebase-admin");
const {ensureWallet, reserveGeneration, settleReservation, WalletError, PRICES, WELCOME_TOKENS} = require("./wallet-core");
const db = admin.firestore();
const stamp = () => admin.firestore.FieldValue.serverTimestamp();
const options = {region: "us-central1", timeoutSeconds: 60};

function auth(request) {
  if (!request.auth) throw new HttpsError("unauthenticated", "Sign in first.");
  return request.auth.uid;
}
exports.ensureDreamWallet = onCall(options, async request => {
  const uid = auth(request);
  try {
    const balances = await ensureWallet(db, uid, stamp);
    return {...balances, prices: PRICES, welcomeTokens: WELCOME_TOKENS};
  } catch (error) {
    // Expose only a bounded diagnostic identifier; never return provider
    // messages, account identifiers, Firestore paths, or stack traces.
    const code = String(error?.code ?? "unknown").toUpperCase();
    const safeCode = /^[A-Z0-9_-]{1,40}$/.test(code) ? code : "UNKNOWN";
    const transient = ["4","10","14","DEADLINE_EXCEEDED","ABORTED","UNAVAILABLE",
      "DEADLINE-EXCEEDED"].includes(safeCode);
    logger.error("Dream wallet initialization failed", {dbCode: safeCode, errorName: error?.name || "Error"});
    throw new HttpsError(transient ? "unavailable" : "internal",
      "Wallet initialization failed on the server. Please try again.", {diagnosticCode: "WALLET_DB_" + safeCode});
  }
});
exports.requestDreamGeneration = onCall(options, async request => {
  const uid = auth(request);
  try { return await reserveGeneration(db, uid, request.data, stamp); }
  catch (error) {
    if (error instanceof WalletError) throw new HttpsError(error.code, error.message);
    logger.error("Dream admission failed", {code: error?.code || "unknown"});
    throw new HttpsError("internal", "Could not queue the dream. Please try again.");
  }
});

// Reconcile a missing trigger, interrupted worker, or privileged deletion. A
// paid request is never repeated automatically. Refunds are atomic and once-only.
exports.reconcileDreamReservations = onSchedule({
  schedule: "every 5 minutes", region: "us-central1", timeoutSeconds: 180, maxInstances: 1,
}, async () => {
  const pending = await db.collection("dreamReservations").where("state", "==", "held").limit(150).get();
  const now = Date.now();
  for (let i = 0; i < pending.docs.length; i += 10) {
    const results = await Promise.allSettled(pending.docs.slice(i, i+10).map(async doc => {
      const ref = db.collection("dreams").doc(doc.id);
      await db.runTransaction(async tx => {
        const [fresh, reservation] = await tx.getAll(ref, doc.ref);
        if (!reservation.exists || reservation.data().state !== "held") return;
        const r = reservation.data();
        const d = fresh.data();
        const millis = value => value?.toMillis?.() || 0;
        let outcome = d?.status;
        if (outcome !== "completed" && outcome !== "failed") {
          const age = now - millis(r.createdAt);
          const processingSince = millis(d?.startedAt) || millis(r.createdAt);
          const shortTimeout = (outcome === "queued" || outcome === "processing") && now - processingSince > 20 * 60_000;
          if (!fresh.exists || shortTimeout || age > 3 * 60 * 60_000) outcome = "failed";
          else return;
        }
        const settlement = await settleReservation(tx, db, doc.id, r.ownerUid, outcome, stamp, true);
        if (fresh.exists) {
          tx.update(ref, {...settlement, ...(d.status !== outcome ? {status: outcome,
            error: "Generation could not finish. Your reserved Dream Tokens were returned.",
            completedAt: stamp()} : {})});
        }
      });
    }));
    results.forEach((result, j) => {
      if (result.status === "rejected") logger.error("Dream wallet reconciliation failed", {dreamId: pending.docs[i+j].id});
    });
  }
});
