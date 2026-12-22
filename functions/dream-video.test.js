"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");

function harness(overrides = {}, available = 1000) {
  const removed = Symbol("delete");
  const record = {ownerUid:"alice", type:"movie", status:"video_ready", description:"flying", movieReservedAt:{toMillis:()=>Date.now()}, ...overrides};
  let present = true;
  const ref = {};
  const snap = () => ({exists: present, data:()=>({...record}), ref, id:"dream1"});
  const db = {
    runTransaction: async fn => fn({
      get: async () => snap(),
      update: (_, patch) => {
        for (const [key,value] of Object.entries(patch)) {
          if (value === removed) delete record[key]; else record[key] = value;
        }
      },
    }),
    collection: () => ({where: function(){return this;}, limit: function(){return this;},
      get: async () => ({docs: present ? [snap()] : []})}),
  };
  const firestore = () => db;
  firestore.FieldValue = {serverTimestamp:()=>({toMillis:()=>Date.now()}), delete:()=>removed};
  let submissions = 0, polls = 0, saves = 0, failDownload = false;
  const settlements = [];
  const client = {submit: async ()=>{submissions++;return "task-123456";},
    poll: async ()=>{polls++; return {status:"SUCCEEDED", output:["https://example.test/video"]};},
    download: async ()=>{if(failDownload)throw Error("network");return Buffer.from("movie");}};
  const files = [];
  const bucket = {file: path => ({getMetadata:async()=>[{size:20}], download:async()=>[Buffer.from("png")],
    save:async (bytes, metadata)=>{saves++;files.push({path,bytes,metadata});}})};
  const modules = {
    "firebase-functions/v2/scheduler":{onSchedule:(_,fn)=>fn},
    "firebase-functions/params":{defineSecret:()=>({value:()=>"mock-secret"})},
    "firebase-functions":{logger:{warn(){}}},
    "firebase-admin":{firestore, storage:()=>({bucket:()=>bucket})},
    "./runway-client":{...require("./runway-client"), createRunwayClient:()=>client},
    "./character-references": require("./character-references"),
    "./wallet-core": {...require("./wallet-core"),
      settleReservation: async (_tx,_db,id,owner,outcome) => {settlements.push(outcome); return {tokenStatus:outcome==="completed"?"spent":"refunded"};},
      refreshProviderCapacity: async () => available,
    },
  };
  const exports={};
  vm.runInNewContext(fs.readFileSync(require.resolve("./dream-video"),"utf8"),{exports,require:name=>modules[name]});
  return {record,files,settlements, run:exports.processDreamVideos, counts:()=>[submissions,polls,saves],
    fail: value=>failDownload=value, delete:()=>present=false};
}
test("a persisted task is polled on later invocation and only completes after MP4 storage save", async () => {
  const h=harness();
  await h.run();
  assert.equal(h.record.status,"video_rendering");
  assert.equal(h.record.videoTaskId,"task-123456");
  assert.deepEqual(h.counts(),[1,0,0]);
  await h.run();
  assert.equal(h.record.status,"completed");
  assert.deepEqual(h.settlements,["completed"]);
  assert.equal(h.record.videoStoragePath,"dreams/alice/dream1/movie.mp4");
  assert.equal(h.files[0].metadata.contentType,"video/mp4");
  assert.equal(h.record.videoTaskId,undefined);
  await h.run();
  assert.deepEqual(h.counts(),[1,1,1]);
});
test("transient media download error retries poll only, never another paid generation", async () => {
  const h=harness();
  await h.run(); h.fail(true); await h.run();
  assert.equal(h.record.status,"video_rendering");
  assert.equal(h.record.videoTaskId,"task-123456");
  h.fail(false); await h.run();
  assert.equal(h.record.status,"completed");
  assert.deepEqual(h.counts(),[1,2,1]);
});
test("expired ambiguous submission fails closed without paying twice", async () => {
  const h=harness({status:"video_submitting",videoLease:Date.now()-1000});
  await h.run();
  assert.equal(h.record.status,"failed");
  assert.deepEqual(h.settlements,["failed"]);
  assert.deepEqual(h.counts(),[0,0,0]);
});
test("unreserved job cannot submit", async () => {
  const h=harness({movieReservedAt:null});
  await h.run();
  assert.equal(h.record.status,"failed");
  assert.deepEqual(h.settlements,["failed"]);
  assert.deepEqual(h.counts(),[0,0,0]);
});

test("low or unavailable provider balance leaves existing movie queued without submission", async () => {
  const h=harness({},0);
  await h.run();
  assert.equal(h.record.status,"video_ready");
  assert.deepEqual(h.counts(),[0,0,0]);
});
