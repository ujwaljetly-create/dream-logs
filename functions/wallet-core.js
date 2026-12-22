"use strict";
const {createHash} = require("node:crypto");
const {validId} = require("./character-references");
const MAX_REFERENCES = 16;

// Beta policy. Store prices/subscriptions are not active.
const WELCOME_TOKENS = 40;
const PRICES = Object.freeze({story: 20, movie: 100});
const RUNWAY_CREDITS_PER_MOVIE = 25;
const RUNWAY_BUFFER = 25;
const RUNWAY_LOW_BALANCE = 250;
const BALANCE_TTL_MS = 3 * 60_000;
const LIMITS = Object.freeze({
  story: {user: 10, project: 50, month: 1000},
  movie: {user: 2, project: 10, month: 300},
});
class WalletError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}
const hash = value => createHash("sha256").update(value).digest("hex");
const walletRef = (db, uid) => db.collection("dreamWallets").doc(uid);
const reservationRef = (db, id) => db.collection("dreamReservations").doc(id);
const capacityRef = db => db.collection("providerCapacity").doc("runway");
function count(value) {
  if (value === undefined) return 0;
  if (!Number.isSafeInteger(value) || value < 0) throw new Error("Invalid wallet counter");
  return value;
}
function walletData(snapshot) {
  if (!snapshot.exists) throw new Error("Wallet missing");
  const d = snapshot.data();
  return {available: count(d.available), reserved: count(d.reserved)};
}
function ledger(tx, ref, id, event, amount, balances, stamp, extra = {}) {
  tx.create(ref.collection("transactions").doc(id), {
    event, amount, availableAfter: balances.available, reservedAfter: balances.reserved,
    createdAt: stamp(), ...extra,
  });
}

async function ensureWallet(db, uid, stamp) {
  const ref = walletRef(db, uid);
  return db.runTransaction(async tx => {
    const snap = await tx.get(ref);
    if (snap.exists) return walletData(snap);
    const balances = {available: WELCOME_TOKENS, reserved: 0};
    tx.create(ref, {...balances, createdAt: stamp(), updatedAt: stamp()});
    ledger(tx, ref, "welcome", "welcome", WELCOME_TOKENS, balances, stamp);
    return balances;
  });
}

async function grantTestTokens(db, uid, amount, reference, stamp) {
  if (!validId(uid) || !Number.isSafeInteger(amount) || amount < 1 || amount > 10000 ||
      typeof reference !== "string" || !/^[A-Za-z0-9_-]{3,100}$/.test(reference)) {
    throw new WalletError("invalid-argument", "Use a UID, 1–10,000 test tokens, and a unique grant reference.");
  }
  await ensureWallet(db, uid, stamp);
  const ref = walletRef(db, uid);
  const id = "test_" + hash(reference);
  return db.runTransaction(async tx => {
    const [snapshot, prior] = await tx.getAll(ref, ref.collection("transactions").doc(id));
    const balances = walletData(snapshot);
    if (prior.exists) {
      if (prior.data().amount !== amount) throw new WalletError("already-exists", "Grant reference used for a different amount.");
      return balances;
    }
    balances.available += amount;
    tx.update(ref, {...balances, updatedAt: stamp()});
    ledger(tx, ref, id, "test_grant", amount, balances, stamp, {reference});
    return balances;
  });
}

function validateRequest(input) {
  if (!input || typeof input !== "object" || typeof input.type !== "string" || !Object.hasOwn(PRICES, input.type) ||
      typeof input.nonce !== "string" || !/^[A-Za-z0-9_-]{10,128}$/.test(input.nonce) ||
      typeof input.description !== "string" || !input.description.trim() || input.description.length > 10000 ||
      !["Cinematic","Fantasy","Realistic","Animated"].includes(input.style) ||
      !Array.isArray(input.castIds) || input.castIds.length > 30 || !input.castIds.every(validId)) {
    throw new WalletError("invalid-argument", "Check your dream description, type, style and cast.");
  }
  const castIds = [...new Set(input.castIds)];
  const photoIds = input.photoIds ?? [];
  if (!Array.isArray(photoIds) || photoIds.length > 10 || !photoIds.every(validId)) {
    throw new WalletError("invalid-argument", "Invalid photo selection.");
  }
  const overrides = input.referencePhotoIds;
  const data = {type: input.type, description: input.description.trim(), style: input.style, castIds, photoIds: [...new Set(photoIds)]};
  if (overrides !== undefined) {
    if (!overrides || typeof overrides !== "object" || Array.isArray(overrides)) {
      throw new WalletError("invalid-argument", "Invalid character photo selection.");
    }
    const entries = Object.entries(overrides).sort(([a], [b]) => a.localeCompare(b));
    if (entries.length > 30 || entries.some(([uid, ids]) =>
      !castIds.includes(uid) || uid.startsWith("persona:") || !Array.isArray(ids) ||
      !ids.length || ids.length > MAX_REFERENCES || !ids.every(validId))) {
      throw new WalletError("invalid-argument", "Invalid character photo selection.");
    }
    data.referencePhotoIds = Object.fromEntries(entries.map(([uid, ids]) => [uid, [...new Set(ids)]]));
  }
  if (input.type === "movie" && input.videoConsent !== true) {
    throw new WalletError("invalid-argument", "Confirm video generation before continuing.");
  }
  return {data, nonce: input.nonce};
}

function providerAvailable(state, now) {
  return state && state.healthy === true && Number.isFinite(state.checkedAtMs) &&
    now - state.checkedAtMs <= BALANCE_TTL_MS && state.checkedAtMs <= now &&
    count(state.availableCredits) >= RUNWAY_CREDITS_PER_MOVIE;
}

async function reserveGeneration(db, uid, input, stamp, date = new Date()) {
  const {data, nonce} = validateRequest(input);
  const id = hash(JSON.stringify([uid, nonce]));
  const fingerprint = hash(JSON.stringify(data));
  const amount = PRICES[data.type];
  const isMovie = data.type === "movie";
  await ensureWallet(db, uid, stamp);
  const wref = walletRef(db, uid);
  const rref = reservationRef(db, id);
  const dref = db.collection("dreams").doc(id);
  const pref = capacityRef(db);
  const day = date.toISOString().slice(0, 10);
  const month = day.slice(0, 7);
  const usage = db.collection(isMovie ? "movieUsage" : "storyUsage");
  const dayProject = usage.doc(day + "_project");
  const dayUser = usage.doc(day + "_" + hash(uid));
  const monthProject = usage.doc(month + "_month_project");
  const limit = LIMITS[data.type];
  return db.runTransaction(async tx => {
    const [rs, ws, ds, project, user, monthly, provider] = await tx.getAll(
      rref, wref, dref, dayProject, dayUser, monthProject, pref);
    if (rs.exists) {
      if (rs.data().ownerUid !== uid || rs.data().fingerprint !== fingerprint) {
        throw new WalletError("already-exists", "This request ID was already used for a different dream.");
      }
      if (!ds.exists) throw new WalletError("failed-precondition", "This dream was deleted. Start a new request.");
      return {dreamId: id, tokenCost: rs.data().amount, repeated: true};
    }
    if (ds.exists) throw new WalletError("already-exists", "Dream request already exists.");
    const balance = walletData(ws);
    if (balance.available < amount) throw new WalletError("failed-precondition", "Not enough Dream Tokens. You need " + amount + " tokens.");
    const total = count(project.data()?.count);
    const personal = count(user.data()?.count);
    const monthlyCount = count(monthly.data()?.count);
    if (total >= limit.project || personal >= limit.user || monthlyCount >= limit.month) {
      throw new WalletError("resource-exhausted", "The beta generation limit has been reached. Please try later.");
    }
    if (isMovie && !providerAvailable(provider.data(), date.getTime())) {
      throw new WalletError("unavailable", "Video generation is temporarily at capacity. Please try again later; no tokens were deducted.");
    }
    balance.available -= amount;
    balance.reserved += amount;
    tx.update(wref, {...balance, updatedAt: stamp()});
    ledger(tx, wref, id + "_hold", "hold", amount, balance, stamp, {dreamId: id, type: data.type});
    tx.create(rref, {ownerUid: uid, amount, type: data.type, state: "held", fingerprint,
      providerCredits: isMovie ? RUNWAY_CREDITS_PER_MOVIE : 0, createdAt: stamp()});
    tx.create(dref, {...data, ownerUid: uid, status: "queued", visibility: "private",
      tokenCost: amount, tokenStatus: "held", createdAt: stamp(),
      ...(isMovie ? {movieReservedAt: stamp()} : {})});
    tx.set(dayProject, {day, count: total + 1}, {merge: true});
    tx.set(dayUser, {day, count: personal + 1}, {merge: true});
    tx.set(monthProject, {month, count: monthlyCount + 1}, {merge: true});
    if (isMovie) {
      const p = provider.data();
      tx.update(pref, {availableCredits: count(p.availableCredits) - RUNWAY_CREDITS_PER_MOVIE,
        heldCredits: count(p.heldCredits) + RUNWAY_CREDITS_PER_MOVIE, revision: count(p.revision) + 1});
    }
    return {dreamId: id, tokenCost: amount, repeated: false};
  });
}

// Called within the same transaction that sets the dream's terminal status.
// All reads precede writes, and a repeated settlement cannot charge/refund twice.
async function settleReservation(tx, db, dreamId, owner, outcome, stamp, expect = false) {
  if (!["completed","failed"].includes(outcome)) throw new Error("Invalid settlement");
  const rref = reservationRef(db, dreamId);
  const snap = await tx.get(rref);
  if (!snap.exists) {
    if (expect) throw new Error("Generation reservation missing");
    return {}; // Legacy jobs created before metering have no reservation.
  }
  const r = snap.data();
  if (r.ownerUid !== owner) throw new Error("Reservation owner mismatch");
  const target = outcome === "completed" ? "spent" : "refunded";
  if (r.state !== "held") {
    if (r.state !== target) throw new Error("Conflicting reservation settlement");
    return {tokenStatus: target};
  }
  const wref = walletRef(db, owner);
  const pref = capacityRef(db);
  const [ws, ps] = await tx.getAll(wref, pref);
  const balance = walletData(ws);
  const amount = count(r.amount);
  const providerCredits = count(r.providerCredits);
  if (!amount || balance.reserved < amount) throw new Error("Invalid reservation balance");
  if (providerCredits && (!ps.exists || count(ps.data().heldCredits) < providerCredits)) {
    throw new Error("Provider reservation mismatch");
  }
  balance.reserved -= amount;
  if (outcome === "failed") balance.available += amount;
  tx.update(wref, {...balance, updatedAt: stamp()});
  tx.update(rref, {state: target, settledAt: stamp()});
  ledger(tx, wref, dreamId + "_" + target, target === "spent" ? "capture" : "refund",
    amount, balance, stamp, {dreamId, type: r.type});
  if (providerCredits) {
    // No immediate credit release: the next confirmed provider balance refresh
    // recalculates capacity, including any actual charges for failed jobs.
    tx.update(pref, {heldCredits: count(ps.data().heldCredits) - providerCredits,
      revision: count(ps.data().revision) + 1});
  }
  return {tokenStatus: target};
}

async function refreshProviderCapacity(db, client, now = Date.now()) {
  const ref = capacityRef(db);
  const before = await ref.get();
  const revision = count(before.data()?.revision);
  let organization;
  try { organization = await client.organization(); }
  catch (_) {
    await db.runTransaction(async tx => {
      const fresh = await tx.get(ref);
      tx.set(ref, {healthy: false, checkedAtMs: now, availableCredits: 0,
        revision: count(fresh.data()?.revision) + 1}, {merge: true});
    });
    return null;
  }
  const creditBalance = Math.floor(organization.creditBalance);
  if (!Number.isSafeInteger(creditBalance) || creditBalance < 0) throw new Error("Invalid Runway balance");
  const success = await db.runTransaction(async tx => {
    const current = await tx.get(ref);
    // A reservation/settlement changed during the network read: retain the more
    // conservative previous state and refresh later.
    if (count(current.data()?.revision) !== revision) return false;
    const heldCredits = count(current.data()?.heldCredits);
    tx.set(ref, {creditBalance, heldCredits, availableCredits: Math.max(0, creditBalance - heldCredits - RUNWAY_BUFFER),
      checkedAtMs: now, healthy: true, lowBalance: creditBalance < RUNWAY_LOW_BALANCE,
      revision: revision + 1,
      maxMonthlyCreditSpend: Number.isFinite(organization.tier?.maxMonthlyCreditSpend) ? organization.tier.maxMonthlyCreditSpend : null,
    }, {merge: true});
    return true;
  });
  return success ? creditBalance : null;
}

module.exports = {WalletError, WELCOME_TOKENS, PRICES, LIMITS, RUNWAY_CREDITS_PER_MOVIE, RUNWAY_BUFFER,
  RUNWAY_LOW_BALANCE, ensureWallet, grantTestTokens, validateRequest, reserveGeneration, settleReservation,
  refreshProviderCapacity, providerAvailable, reservationRef, capacityRef};
