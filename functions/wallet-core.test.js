"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const {ensureWallet, reserveGeneration, settleReservation, grantTestTokens,
  refreshProviderCapacity, providerAvailable, validateRequest, PRICES, LIMITS} = require("./wallet-core");

function harness() {
  const records = new Map();
  const date = new Date("2026-12-21T12:00:00Z");
  const stamp = () => ({toMillis: () => date.getTime()});
  const snapshot = ref => ({exists: records.has(ref.path), data: () => records.get(ref.path), ref, id: ref.id});
  const ref = path => ({
    path, id: path.split("/").at(-1), get: async () => snapshot(ref(path)),
    collection: name => ({doc: id => ref(path + "/" + name + "/" + id)}),
  });
  let tail = Promise.resolve();
  const db = {
    collection: name => ({doc: id => ref(name + "/" + id),
      where(field, op, value) {
        assert.equal(op,"==");
        return {limit(n) {return {get: async () => ({
          docs: [...records.keys()].filter(k=>k.startsWith(name+"/") && k.split("/").length===2 && records.get(k)[field]===value)
            .slice(0,n).map(k=>snapshot(ref(k))),
        })};}};
      }}),
    runTransaction: fn => {
      // Serialize transactions and stage writes so a rejected transaction rolls back.
      const run = tail.then(async () => {
        const writes = [];
        const read = r => {
          assert.equal(writes.length, 0, "Reads must precede writes");
          return snapshot(r);
        };
        const result = await fn({get: async r => read(r), getAll: async (...refs) => refs.map(read),
          create: (r, data) => writes.push(() => {
            assert.equal(records.has(r.path), false, "create must not overwrite");
            records.set(r.path, data);
          }),
          set: (r, data, options) => writes.push(() => records.set(r.path,
            options?.merge ? {...records.get(r.path), ...data} : data)),
          update: (r, data) => writes.push(() => {
            assert.equal(records.has(r.path), true, "update must exist");
            records.set(r.path, {...records.get(r.path), ...data});
          }),
        });
        writes.forEach(write => write());
        return result;
      });
      tail = run.catch(() => {});
      return run;
    },
  };
  const input = (nonce, type = "story") => ({type, nonce, description:"Flying above clouds",
    style:"Cinematic", castIds:["alice"], referencePhotoIds:{}, ...(type === "movie" ? {videoConsent:true} : {})});
  const reserve = (nonce, type = "story", uid = "alice") => reserveGeneration(db, uid, input(nonce, type), stamp, date);
  const wallet = (uid = "alice") => records.get("dreamWallets/" + uid);
  const capacity = () => records.get("providerCapacity/runway");
  const refresh = balance => refreshProviderCapacity(db, {organization: async () => ({creditBalance:balance})}, date.getTime());
  const settle = (id, outcome, uid = "alice") => db.runTransaction(async tx => {
    const d = db.collection("dreams").doc(id);
    await tx.get(d);
    const settlement = await settleReservation(tx, db, id, uid, outcome, stamp, true);
    tx.update(d, {status:outcome,...settlement});
  });
  return {records,db,date,stamp,reserve,wallet,capacity,refresh,settle,input};
}

test("one welcome grant, reserve on request, capture on completed, no duplicate debit", async () => {
  const h=harness();
  await Promise.all([ensureWallet(h.db,"alice",h.stamp),ensureWallet(h.db,"alice",h.stamp)]);
  assert.equal(h.wallet().available,40);
  const [first, repeat] = await Promise.all([h.reserve("nonce-00000001"),h.reserve("nonce-00000001")]);
  assert.equal(first.dreamId,repeat.dreamId);
  assert.equal(h.wallet().available,20);
  assert.equal(h.wallet().reserved,20);
  await h.settle(first.dreamId,"completed");
  await h.settle(first.dreamId,"completed");
  assert.equal(h.wallet().available,20);
  assert.equal(h.wallet().reserved,0);
  assert.equal(h.records.get("dreams/"+first.dreamId).tokenStatus,"spent");
  assert.equal([...h.records.keys()].filter(k=>k.includes("/transactions/")).length,3);
});
test("failed result returns held tokens once; conflicting capture is refused", async () => {
  const h=harness();
  const r=await h.reserve("nonce-00000002");
  await h.settle(r.dreamId,"failed");
  await h.settle(r.dreamId,"failed");
  assert.equal(h.wallet().available,40);
  assert.equal(h.wallet().reserved,0);
  await assert.rejects(h.settle(r.dreamId,"completed"),/Conflicting/);
});
test("concurrent generation cannot overspend welcome tokens", async () => {
  const h=harness();
  const results=await Promise.allSettled([1,2,3].map(i=>h.reserve("nonce-0000000"+i)));
  assert.equal(results.filter(r=>r.status==="fulfilled").length,2);
  assert.equal(h.wallet().available,0);
  assert.equal(h.wallet().reserved,40);
});
test("provider capacity required before movie charge and is reserved/released atomically", async () => {
  const h=harness();
  await grantTestTokens(h.db,"alice",300,"beta-01",h.stamp);
  await assert.rejects(h.reserve("nonce-movie001","movie"),{code:"unavailable"});
  assert.equal(h.wallet().available,340);
  await h.refresh(50);
  assert.equal(h.capacity().availableCredits,25);
  const movie=await h.reserve("nonce-movie001","movie");
  assert.equal(h.capacity().heldCredits,25);
  assert.equal(h.capacity().availableCredits,0);
  assert.equal(h.wallet().available,240);
  await assert.rejects(h.reserve("nonce-movie002","movie"),{code:"unavailable"});
  await h.settle(movie.dreamId,"failed");
  assert.equal(h.capacity().heldCredits,0);
  assert.equal(h.capacity().availableCredits,0); // no optimistic top-up after failure
  assert.equal(h.wallet().available,340);
  await h.refresh(100);
  assert.equal(h.capacity().availableCredits,75);
});
test("beta grant is idempotent and daily limits apply even after refunds", async () => {
  const h=harness();
  await grantTestTokens(h.db,"alice",500,"beta-0001",h.stamp);
  await grantTestTokens(h.db,"alice",500,"beta-0001",h.stamp);
  assert.equal(h.wallet().available,540);
  await h.refresh(1000);
  for(let i=0;i<LIMITS.movie.user;i++){
    const r=await h.reserve("nonce-limit00"+i,"movie");
    await h.settle(r.dreamId,"failed");
  }
  await assert.rejects(h.reserve("nonce-limit999","movie"),{code:"resource-exhausted"});
  assert.equal(h.wallet().available,540);
});
test("stale/failed balance check closes admission, held reservations deducted on refresh", async () => {
  const h=harness();
  await h.refresh(1000);
  assert.equal(providerAvailable(h.capacity(),h.date.getTime()+181000),false);
  await grantTestTokens(h.db,"alice",200,"beta-02",h.stamp);
  await h.reserve("nonce-movie003","movie");
  await h.refresh(1000);
  assert.equal(h.capacity().availableCredits,950);
  await refreshProviderCapacity(h.db,{organization:async()=>{throw Error("provider offline");}},h.date.getTime());
  assert.equal(h.capacity().healthy,false);
  assert.equal(h.capacity().heldCredits,25);
  await assert.rejects(h.reserve("nonce-movie004","movie"),{code:"unavailable"});
});
test("nonce bound to payload and user, provider and amount are server-controlled", async () => {
  const h=harness();
  const input={...h.input("nonce-unique99"),tokenCost:0,ownerUid:"victim",status:"completed"};
  const result=await reserveGeneration(h.db,"alice",input,h.stamp,h.date);
  const stored=h.records.get("dreams/"+result.dreamId);
  assert.equal(stored.ownerUid,"alice");
  assert.equal(stored.status,"queued");
  assert.equal(stored.tokenCost,PRICES.story);
  await assert.rejects(reserveGeneration(h.db,"alice",{...input,description:"different"},h.stamp,h.date),{code:"already-exists"});
  const other=await h.reserve("nonce-unique99","story","bob");
  assert.notEqual(other.dreamId,result.dreamId);
  assert.throws(()=>validateRequest({...h.input("nonce-notallowed","movie"),videoConsent:false}),/Confirm/);
});
test("global daily project quota cannot be evaded by using more accounts", async () => {
  const h=harness();
  await h.refresh(10000);
  for(let i=0;i<LIMITS.movie.project;i++){
    const uid="user"+i;
    await grantTestTokens(h.db,uid,100,"beta-all",h.stamp);
    await h.reserve("nonce-project1","movie",uid);
  }
  await grantTestTokens(h.db,"extra",100,"beta-all",h.stamp);
  await assert.rejects(h.reserve("nonce-project1","movie","extra"),{code:"resource-exhausted"});
  assert.equal(h.wallet("extra").available,140);
  assert.equal(h.capacity().heldCredits,LIMITS.movie.project*25);
});
test("a stale provider read cannot overwrite a newer reservation", async () => {
  const h=harness();
  await h.refresh(1000);
  await grantTestTokens(h.db,"alice",200,"beta-race",h.stamp);
  let release, entered;
  const waiting = new Promise(resolve=>release=resolve);
  const started = new Promise(resolve=>entered=resolve);
  const refresh = refreshProviderCapacity(h.db,{organization:async()=>{entered();await waiting;return {creditBalance:1000};}},h.date.getTime());
  await started;
  await h.reserve("nonce-race0001","movie");
  release();
  assert.equal(await refresh,null);
  assert.equal(h.capacity().heldCredits,25);
  assert.equal(h.capacity().availableCredits,950);
});

function loadWalletFunctions(h) {
  const firestore = () => h.db;
  firestore.FieldValue = {serverTimestamp:h.stamp};
  class HttpsError extends Error { constructor(code,message,details){super(message);this.code=code;this.details=details;} }
  const mods = {
    "firebase-functions/v2/https": {onCall:(_,fn)=>fn,HttpsError},
    "firebase-functions/v2/scheduler": {onSchedule:(_,fn)=>fn},
    "firebase-functions": {logger:{error(){}}},
    "firebase-admin": {firestore},
    "./wallet-core": require("./wallet-core"),
  };
  const exports = {};
  class Clock extends Date { static now(){return h.date.getTime()+21*60_000;} }
  vm.runInNewContext(fs.readFileSync(require.resolve("./wallet"),"utf8"),
    {exports, require:name=>mods[name], Date:Clock});
  return exports;
}
test("reconciler refunds a timed out queued reservation exactly once", async () => {
  const h=harness();
  const r=await h.reserve("nonce-watchdog1");
  const functions=loadWalletFunctions(h);
  await functions.reconcileDreamReservations();
  await functions.reconcileDreamReservations();
  assert.equal(h.wallet().available,40);
  assert.equal(h.wallet().reserved,0);
  assert.equal(h.records.get("dreams/"+r.dreamId).status,"failed");
  assert.equal(h.records.get("dreams/"+r.dreamId).tokenStatus,"refunded");
});
test("wallet callable requires authentication", async () => {
  const h=harness();
  const functions=loadWalletFunctions(h);
  await assert.rejects(functions.ensureDreamWallet({}),{code:"unauthenticated"});
  await assert.rejects(functions.requestDreamGeneration({data:h.input("nonce-nouser1")}),{code:"unauthenticated"});
  assert.equal(h.records.size,0);
});

test("wallet initialization reports sanitized database diagnostics without leaking raw server errors", async () => {
  const h=harness();
  const functions=loadWalletFunctions(h);
  h.db.runTransaction=async()=>{throw Object.assign(new Error("private server path or key"),{code:7});};
  await assert.rejects(functions.ensureDreamWallet({auth:{uid:"alice"}}), error =>
    error.code==="internal" && error.details.diagnosticCode==="WALLET_DB_7" && !error.message.includes("private"));
  h.db.runTransaction=async()=>{throw Object.assign(new Error("private request"),{code:14});};
  await assert.rejects(functions.ensureDreamWallet({auth:{uid:"alice"}}), error =>
    error.code==="unavailable" && error.details.diagnosticCode==="WALLET_DB_14");
});
