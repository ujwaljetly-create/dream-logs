# Dream Movie — Runway integration

## Configuration and deployment

1. On https://dev.runway.com/ select or create a project specifically for Dream Logs.
2. Under API keys, create a key called Dream Logs Backend. Copy it securely.
3. Use the project's balance or Billing to purchase a small amount of API credits. Creative plans are separate from Dev API credits. Leave automatic recharge disabled for testing.
4. From the repository root in VS Code run:

```sh
git pull origin main
flutter pub get
firebase functions:secrets:set RUNWAYML_API_SECRET --project dream-logs
firebase deploy --only "firestore:rules,firestore:indexes,functions:generateDreamStory,functions:processDreamVideos" --project dream-logs
flutter run
```

Paste the Runway key at the Firebase CLI secret prompt, not into source code, Flutter, chat, or a committed .env file. If asked to enable Cloud Scheduler or other required Google APIs, approve enabling them for this project's deployment. Firebase must be on Blaze. Existing OPENAI_API_KEY secret remains in use for the opening image. Wait for the Firestore index to finish building before testing.

The scheduled function uses Cloud Scheduler (every minute, us-central1). It can continue a task after the app closes. The Firebase project pays for Cloud Functions, Scheduler, Firestore, and Storage operations as applicable. No local Python or GPU is required.

## Model and cost

The first version uses a square 960x960, 5-second Gen-4 Turbo clip (gen4_turbo) animated from the existing OpenAI image pipeline. Runway's published rate is 5 credits/second, credits cost US$0.01 each; one 5-second generation is 25 credits, about US$0.25 for Runway alone. The initial image and Firebase charges are additional. The images are based on the same selected/default cast reference photos. The generated frame and motion prompt go to Runway; raw cast reference photos are not separately uploaded to Runway. Identity fidelity is not guaranteed.

Fixed test limits: 2 movie attempts per authenticated user per UTC day and 10 movie attempts per UTC day for the whole Firebase project (including failures). The limits are checked transactionally before any movie keyframe generation, in server-only movieUsage records. They are not a provider account-wide spend cap and do not apply to image-only Dream Stories. These are temporary limits, not a user payment or token system. Keep auto-recharge disabled and use a separate Runway Dev project to limit spend.

Video is a single silent clip in this version; no multi-scene sequence, voice, audio, or paid credit purchases yet. The media file is stored under dreams/{ownerUid}/{dreamId}/movie.mp4, using the same authenticated Storage access rules as images. Runway's temporary output URL is downloaded by the backend and is not saved to Firestore. The mobile player retrieves the file using Firebase credentials, plays from a temporary app file, and removes it on exit. Web playback is not enabled. Regeneration creates a new job and consumes another attempt.

## Status lifecycle

queued → processing (OpenAI opening frame) → video_ready → video_submitting → video_rendering (Runway task ID persisted) → completed (MP4 saved)

A rejected operation transitions to failed. A network outage while polling/downloading retries the existing task, not a paid generation. A submission with an unknown result expires instead of being automatically resubmitted, avoiding duplicate paid requests. A job deleted after submission can still incur charges. Movie completion may take several minutes; a task can render for up to two hours before the app treats it as timed out. Failed jobs are available in My Dreams with an error and Regenerate action.

## Smoke test

- Choose Dream Movie in Create Dream and select cast photos.
- Submit a simple action: "My friend and I are flying above clouds on a dinosaur. The dinosaur flaps its wings and we look at each other."
- Watch the progress labels, then exit to Home. Check the completed clip in My Dreams and play it.
- Use Save / Send to export the MP4; Share to Selected friends and play from the other user's chat. Publish and play from the public feed or the Zzzz avatar.
- Check that image-only Dream Story still works. Try a third movie on one account in a UTC day and confirm the limit error.

Logs:

```sh
firebase functions:log --only generateDreamStory --project dream-logs
firebase functions:log --only processDreamVideos --project dream-logs
```

The backend logs the dream ID, stage and upstream HTTP status without logging the Runway key or signed video URLs.

Local backend test (from repo root on Node.js 22): 

```sh
cd functions
node --test
```

Tests mock Firestore transactions and Runway responses; they do not make any paid API requests.

References:
- https://docs.dev.runwayml.com/guides/pricing/
- https://docs.dev.runwayml.com/guides/setup/
- https://docs.dev.runwayml.com/api/
- https://docs.dev.runwayml.com/assets/inputs/
- https://docs.dev.runwayml.com/assets/outputs/
