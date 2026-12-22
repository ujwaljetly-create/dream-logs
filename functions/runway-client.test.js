"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const {createRunwayClient, frameDataUri, motionPrompt, MODEL, DURATION, RATIO, MAX_VIDEO_BYTES} = require("./runway-client");
const {reserveMovie, PER_USER_PER_DAY, PROJECT_PER_DAY} = require("./movie-policy");
const png = Buffer.from([137,80,78,71,13,10,26,10,1,2,3,4]);
const mp4 = Buffer.from([0,0,0,16,102,116,121,112,105,115,111,109]);
const json = (value, status = 200) => new Response(JSON.stringify(value), {status});

test("movie uses a square, fixed-duration Gen-4 Turbo request, not client-controlled parameters", async () => {
  const client = createRunwayClient("test-only-key", async (url, options) => {
    assert.equal(url, "https://api.dev.runwayml.com/v1/image_to_video");
    assert.equal(options.method, "POST");
    assert.equal(options.headers["X-Runway-Version"], "2024-11-06");
    assert.equal(options.headers.Authorization, "Bearer test-only-key");
    const body = JSON.parse(options.body);
    assert.equal(body.model, MODEL);
    assert.equal(body.duration, DURATION);
    assert.equal(body.ratio, RATIO);
    assert.equal(body.promptImage, frameDataUri(png));
    assert.match(body.promptText, /flying on a dinosaur/);
    return json({id:"task-123456"});
  });
  assert.equal(await client.submit(png, "flying on a dinosaur"), "task-123456");
  assert.equal(DURATION, 5);
  assert.equal(Array.from(motionPrompt("x".repeat(4000))).length, 950);
  assert.throws(() => frameDataUri(Buffer.from("bad")), /invalid_frame/);
});

test("large PNG uses Runway private ephemeral upload without exposing Firebase URLs", async () => {
  const large = Buffer.alloc(4_000_000); png.copy(large);
  assert.equal(frameDataUri(large), null);
  const calls = [];
  const client = createRunwayClient("secret", async (url, options) => {
    calls.push(url);
    if (url.endsWith("/uploads")) return json({uploadUrl:"https://example.test/upload", fields:{key:"xyz"}, runwayUri:"runway://asset"});
    if (url.endsWith("/upload")) {
      assert.equal(options.headers, undefined);
      assert.equal(options.body.get("key"), "xyz");
      assert.equal(options.body.get("file").size, large.length);
      return new Response(null, {status:204});
    }
    assert.equal(JSON.parse(options.body).promptImage, "runway://asset");
    return json({id:"task-123456"});
  });
  assert.equal(await client.submit(large, "dream"), "task-123456");
  assert.equal(calls.length, 3);
});

test("poll and download never retry a paid submission or forward the API key to output CDN", async () => {
  const client = createRunwayClient("secret", async (url, options) => {
    if (url.includes("/tasks/")) {
      assert.equal(url, "https://api.dev.runwayml.com/v1/tasks/task-123456");
      assert.equal(options.method, "GET");
      return json({status:"SUCCEEDED", output:["https://example.test/video.mp4"]});
    }
    assert.equal(options.headers, undefined);
    return new Response(mp4);
  });
  const task = await client.poll("task-123456");
  assert.deepEqual(await client.download(task.output[0]), mp4);
  await assert.rejects(client.download("http://example.test/video"), /invalid_url/);
  await assert.rejects(client.poll("../bad"), /invalid_task_id/);
});

test("provider errors are sanitized and oversized/invalid media are rejected", async () => {
  const client = createRunwayClient("secret", async () => json({error:"private prompt/key"}, 401));
  await assert.rejects(client.submit(png, "dream"), error => error.status === 401 && !error.message.includes("private"));
  const tooLarge = createRunwayClient("secret", async () => new Response(mp4, {headers:{"content-length":String(MAX_VIDEO_BYTES + 1)}}));
  await assert.rejects(tooLarge.download("https://example.test/video"), /video_too_large/);
  const invalid = createRunwayClient("secret", async () => new Response("not a movie"));
  await assert.rejects(invalid.download("https://example.test/video"), /invalid_mp4/);
});

test("reservation caps attempts per user and across the project, resets at UTC midnight", async () => {
  const records = new Map();
  const db = {collection: () => ({doc: id => id})};
  const tx = {getAll: async (...ids) => ids.map(id => ({data: () => records.get(id)})),
    set: (id, data) => records.set(id, data)};
  const date = new Date("2026-12-21T23:59:00Z");
  for (let i = 0; i < PER_USER_PER_DAY; i++) assert.equal(await reserveMovie(tx, db, "alice", date), true);
  assert.equal(await reserveMovie(tx, db, "alice", date), false);
  for (let i = PER_USER_PER_DAY; i < PROJECT_PER_DAY; i++) assert.equal(await reserveMovie(tx, db, "user" + i, date), true);
  assert.equal(await reserveMovie(tx, db, "bob", date), false);
  assert.equal(await reserveMovie(tx, db, "alice", new Date("2026-12-22T00:00:00Z")), true);
});

test("organization balance uses authenticated provider endpoint", async () => {
  const client = createRunwayClient("secret", async (url,options) => {
    assert.equal(url,"https://api.dev.runwayml.com/v1/organization");
    assert.equal(options.headers.Authorization,"Bearer secret");
    return json({creditBalance:1000,tier:{maxMonthlyCreditSpend:20000}});
  });
  assert.equal((await client.organization()).creditBalance,1000);
  const invalid=createRunwayClient("secret",async()=>json({creditBalance:"bad"}));
  await assert.rejects(invalid.organization(),/invalid_balance/);
});
