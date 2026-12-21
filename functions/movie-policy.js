"use strict";
const {createHash} = require("node:crypto");

// Conservative testing limits; no paid tokens/subscriptions are enabled yet.
// These cover attempted keyframe + movie jobs (including failures), not just completed videos.
const PER_USER_PER_DAY = 2;
const PROJECT_PER_DAY = 10;

async function reserveMovie(tx, db, uid, date = new Date()) {
  const day = date.toISOString().slice(0, 10);
  const userId = createHash("sha256").update(uid).digest("hex");
  const collection = db.collection("movieUsage");
  const project = collection.doc(day + "_project");
  const user = collection.doc(day + "_" + userId);
  const [globalDoc, userDoc] = await tx.getAll(project, user);
  const total = Number(globalDoc.data()?.count || 0);
  const personal = Number(userDoc.data()?.count || 0);
  if (total >= PROJECT_PER_DAY || personal >= PER_USER_PER_DAY) return false;
  tx.set(project, {day, count: total + 1}, {merge: true});
  tx.set(user, {day, count: personal + 1}, {merge: true});
  return true;
}
module.exports = {reserveMovie, PER_USER_PER_DAY, PROJECT_PER_DAY};
