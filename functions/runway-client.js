"use strict";

const MODEL = "gen4_turbo";
const DURATION = 5;
const RATIO = "960:960";
const MAX_VIDEO_BYTES = 50 * 1024 * 1024;
const MAX_FRAME_BYTES = 16 * 1024 * 1024;
const DATA_URI_LIMIT = 5_000_000;
const API = "https://api.dev.runwayml.com/v1";
const VERSION = "2024-11-06";

class RunwayError extends Error {
  constructor(stage, status) {
    super("Runway " + stage + (status ? " HTTP " + status : " failed"));
    this.stage = stage;
    this.status = status;
  }
}

function motionPrompt(description) {
  const prefix = "Animate the supplied dream scene as one continuous cinematic shot. Preserve the composition, character identities, and outfits. Show natural movement, expressive gestures, environmental motion and a smooth camera move. Dream action: ";
  return Array.from(prefix + String(description || "").trim()).slice(0, 950).join("");
}

function frameDataUri(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 8 || bytes.length > MAX_FRAME_BYTES ||
      !bytes.subarray(0, 8).equals(Buffer.from([137,80,78,71,13,10,26,10]))) {
    throw new RunwayError("invalid_frame");
  }
  const encoded = "data:image/png;base64," + bytes.toString("base64");
  return encoded.length <= DATA_URI_LIMIT ? encoded : null;
}

function httpsUrl(value) {
  const url = new URL(value);
  if (url.protocol !== "https:" || url.username || url.password) throw new RunwayError("invalid_url");
  return url.href;
}

function createRunwayClient(key, fetcher = fetch) {
  async function request(path, method, data) {
    const response = await fetcher(API + path, {
      method,
      headers: {Authorization: "Bearer " + key, "X-Runway-Version": VERSION, "Content-Type": "application/json"},
      ...(data ? {body: JSON.stringify(data)} : {}),
      signal: AbortSignal.timeout(45_000),
      redirect: "error",
    });
    if (!response.ok) throw new RunwayError(path.split("/")[1], response.status);
    return response.json();
  }

  async function uploadFrame(bytes) {
    const dataUri = frameDataUri(bytes);
    if (dataUri) return dataUri;
    const upload = await request("/uploads", "POST", {filename: "dream.png", type: "ephemeral"});
    if (typeof upload.runwayUri !== "string" || !upload.runwayUri.startsWith("runway://") ||
        !upload.fields || typeof upload.fields !== "object") throw new RunwayError("upload_response");
    const form = new FormData();
    for (const [name, value] of Object.entries(upload.fields)) form.append(name, String(value));
    form.append("file", new Blob([bytes], {type: "image/png"}), "dream.png");
    const response = await fetcher(httpsUrl(upload.uploadUrl), {
      method: "POST", body: form, signal: AbortSignal.timeout(45_000), redirect: "error",
    });
    if (!response.ok) throw new RunwayError("upload", response.status);
    return upload.runwayUri;
  }

  async function submit(bytes, description) {
    const promptImage = await uploadFrame(bytes);
    const task = await request("/image_to_video", "POST", {
      model: MODEL, promptImage, promptText: motionPrompt(description),
      ratio: RATIO, duration: DURATION,
    });
    if (typeof task.id !== "string" || !/^[A-Za-z0-9_-]{8,128}$/.test(task.id)) {
      throw new RunwayError("missing_task_id");
    }
    return task.id;
  }

  async function poll(id) {
    if (typeof id !== "string" || !/^[A-Za-z0-9_-]{8,128}$/.test(id)) throw new RunwayError("invalid_task_id");
    return request("/tasks/" + encodeURIComponent(id), "GET");
  }

  async function download(url) {
    const response = await fetcher(httpsUrl(url), {
      signal: AbortSignal.timeout(60_000), redirect: "error",
    });
    if (!response.ok || !response.body) throw new RunwayError("download", response.status);
    const declared = Number(response.headers.get("content-length") || 0);
    if (declared > MAX_VIDEO_BYTES) throw new RunwayError("video_too_large");
    const chunks = [];
    let total = 0;
    const reader = response.body.getReader();
    try {
      while (true) {
        const {done, value} = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (total > MAX_VIDEO_BYTES) throw new RunwayError("video_too_large");
        chunks.push(Buffer.from(value));
      }
    } finally {
      await reader.cancel().catch(() => {});
    }
    const bytes = Buffer.concat(chunks);
    if (bytes.length < 12 || bytes.subarray(4, 8).toString("ascii") !== "ftyp") {
      throw new RunwayError("invalid_mp4");
    }
    return bytes;
  }

  async function organization() {
    const result = await request("/organization", "GET");
    if (typeof result.creditBalance !== "number" || !Number.isFinite(result.creditBalance) || result.creditBalance < 0) {
      throw new RunwayError("invalid_balance");
    }
    return result;
  }

  return {submit, poll, download, organization};
}

module.exports = {createRunwayClient, RunwayError, motionPrompt, frameDataUri, MODEL, DURATION, RATIO, MAX_FRAME_BYTES, MAX_VIDEO_BYTES};
