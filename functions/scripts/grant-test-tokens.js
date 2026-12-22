"use strict";
// Privileged operator tool. Never run this from a user's device, expose as a
// callable, or distribute service-account credentials in the mobile app.
const admin = require("firebase-admin");
const {grantTestTokens} = require("../wallet-core");

async function main() {
  const [uid, amountArg, reference] = process.argv.slice(2);
  if (!uid || !amountArg || !reference || process.argv.length !== 5) {
    throw Error("Usage: node scripts/grant-test-tokens.js USER_UID AMOUNT UNIQUE_REFERENCE");
  }
  admin.initializeApp({projectId: "dream-logs", credential: admin.credential.applicationDefault()});
  const db = admin.firestore();
  const profile = await db.collection("users").doc(uid).get();
  if (!profile.exists) throw Error("No Dream Logs profile exists with that UID.");
  const balances = await grantTestTokens(db, uid, Number(amountArg), reference,
    () => admin.firestore.FieldValue.serverTimestamp());
  console.log("Beta grant recorded. Available:", balances.available, "Reserved:", balances.reserved);
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
