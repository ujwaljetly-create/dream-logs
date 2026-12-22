# Dream Tokens — beta wallet and spending controls

## Deployment

Run from the repository root:

```sh
git pull origin main
flutter pub get
firebase deploy --only "firestore:rules,firestore:indexes,functions" --project dream-logs
flutter run
```

The existing OPENAI_API_KEY and RUNWAYML_API_SECRET secrets must be configured in Firebase. If Runway is not configured, set it using `firebase functions:secrets:set RUNWAYML_API_SECRET --project dream-logs`. Paste only into the Firebase secret prompt. The Runway scheduler must be deployed and have run successfully before video admission succeeds; allow a few minutes. The Firebase project must have billing enabled. No payment/subscription products are connected in this change.

**Compatibility:** Older app builds cannot generate dreams after these Firestore rules deploy. They must be updated because all new dreams are created through the authenticated metered callable. Existing completed dreams remain readable/shareable. Existing unmetered queued dreams fail with an update message; already-running legacy video tasks may finish without a token reservation. Active dreams cannot be edited or deleted until they reach a terminal state.

## Wallet behavior

- One-time 40 welcome tokens on first wallet setup for each authenticated account.
- Image: 20 tokens. Five-second movie: 100 tokens. These are provisional beta prices, server-controlled.
- Requests have a unique client nonce scoped to the authenticated UID. The backend validates the payload, reserves tokens, reserves capacity (movies), counts an attempt, and creates the dream atomically. A retry with the same nonce and same payload returns the existing dream, not a second bill.
- The client reuses a nonce for a network retry within the same running app instance. If the app is closed during an uncertain response, check My Dreams before issuing another generation. A deliberately new request is a new attempt.
- The wallet stores available and reserved balances. A hold reduces available tokens; completed delivery converts the hold to spent, and a failure returns it. Transaction history displays welcome grants, test grants, holds, captures and refunds. No client can write wallet balances, reservations, ledger entries, provider capacity or quota counters.
- A scheduled reconciliation runs every 5 minutes and returns reservations for missing/terminal/stale jobs. A queued/processing job can time out after 20 minutes; overall reservation timeout is 3 hours. There is no automatic second paid generation. Some unsuccessful provider operations can still cost the developer money even when the user's tokens are restored.
- Each user's data is private in Firestore. Wallet opening and generation require authentication. Firebase App Check and production payment verification should be enabled before a public paid launch.

## Runway and operational limits

The worker retrieves Runway's authenticated organization creditBalance approximately every minute. It records a server-only capacity snapshot and tier cap. Admission requires a successful snapshot less than 3 minutes old and sufficient capacity after existing reservations and a 25-credit safety buffer. At submission, the worker also uses a freshly checked balance to budget concurrent requests. If balance verification fails, new submissions pause; already-submitted tasks are polled. A queued movie may display a capacity wait message, then fail/refund if it times out. Low balance (<250 credits) and unavailable checks are logged to Cloud Functions (no key or prompt in the log). This is a conservative estimate, not a guarantee against provider-side spending elsewhere, balance delays, rate limits, or failed recharge payments.

Temporary server-side limits count attempted jobs, not successes (UTC calendar day/month):
- Movie: 2 per user/day; 10 per project/day; 300 per project/month.
- Story: 10 per user/day; 50 per project/day; 1,000 per project/month.
- Movie keyframe image requests are counted as part of the movie attempt, not the standalone story quota.
- The monthly movie limit corresponds to up to 7,500 Runway credits (US$75 at current Gen-4 Turbo pricing) for this app's newly admitted jobs, plus opening images/cloud charges. Actual provider spend can differ across dates due to queueing, provider price changes and unrelated usage. This is not a hard provider billing cap.

The scheduler and reconciliation incur normal Firebase/Google Cloud charges. Runway's automatic recharge is a separate setting in the developer portal. No automatic recharge is enabled or changed by this code. Keep a separate Runway project for Dream Logs. Configure monitoring alerts and a provider spending limit before opening sales.

## Grant test tokens (project operator only)

Default welcome tokens are intentionally insufficient for a video. For Tester1/Tester2, copy the exact UID under Firebase Console > Authentication > Users. From the repository root, authenticate Google Application Default Credentials on your own computer with an account authorized to manage this Firebase project's Firestore database:

```sh
gcloud auth application-default login
gcloud auth application-default set-quota-project dream-logs
cd functions
npm install
node scripts/grant-test-tokens.js "PASTE_TESTER_UID_HERE" 200 tester1-beta-001
cd ..
```

The grant creates the wallet first if needed, then adds 200 beta tokens. Re-running with the same reference and UID does not grant twice. Use a different unique reference for an intended new grant; reuse the same reference when retrying a failed command. The script is privileged and hardcoded to the dream-logs project. It checks the user's Firestore profile exists. Never ship it in the app or add a public token-grant callable. Google IAM permissions for Firestore are required; do not give ordinary users access. No actual money is collected.

## Test

1. Open Home, Create, or Profile and tap the token wallet. Check 40 welcome tokens and transaction history.
2. Start an image. Available decreases by 20 and reserved increases by 20. Completion clears the reservation and records spent; failure refunds 20.
3. Grant a test account 200 beta tokens. Submit a movie. Check 100 reserved and later spent/refunded.
4. Retry the same HTTP request with the same nonce and observe no duplicate reservation. Check that insufficient tokens and unavailable provider capacity prevent creating another dream.
5. Check quota tests and two-user privacy. Do not intentionally spend all live Runway credits just to test failures.
6. Run local mocked backend tests: `cd functions`, `node --test`.

All real subscription checkout, paid token top-ups, receipt verification, renewal/refund/chargeback handling, administrator UI, real notification alerts, and production scaling remain separate milestones. Do not sell Dream Tokens until verified payment ingestion and production controls are implemented.

## Wallet connection troubleshooting

If opening the wallet fails, retry and record the displayed stage/code and optional WALLET_DB identifier. Existing wallets are read from authenticated Firestore directly; new wallets call ensureDreamWallet once per account. Check the deployed functions and logs from the project root:

```sh
firebase functions:list --project dream-logs
firebase functions:log --only ensureDreamWallet --project dream-logs
```

- Firestore wallet / permission-denied: ensure the current Firestore rules are deployed and you are signed into the correct project.
- Wallet initialization / not-found: check that ensureDreamWallet is deployed in us-central1.
- WALLET_DB_7: check the function runtime service account's Firestore IAM access. Do not relax wallet write rules.
- WALLET_DB_14 or unavailable: retry after checking network/service availability.

If necessary redeploy the wallet function and rules:

```sh
firebase deploy --only "firestore:rules,functions:ensureDreamWallet" --project dream-logs
```

Inspect the Firebase CLI deployment result; do not assume success if function creation failed. The wallet does not need a Runway key or an OpenAI call for initialization. All balance writes remain server-only.
