# Chat, sharing and public dreams

## Deploy

From the repository root, run:
```sh
git pull origin main
flutter pub get
firebase deploy --only firestore:rules,firestore:indexes,functions:openChat,functions:sendChatMessage,functions:shareDream,functions:registerChatDevice,functions:notifyChatMessage --project dream-logs
flutter run
```

The app and Firestore rules should be updated together. Old app versions cannot change dream visibility directly after deploying these rules. Firebase indexes may take a few minutes to finish building. Android users must allow notification permission. Cloud project messaging must be enabled and the function service account must have FCM send permission. iOS requires APNs setup before push can be verified; web push is not configured here.

## Two-account smoke test

1. Sign into accepted friends on two Android devices; grant notifications.
2. From Home tap the Inbox icon, then New message. Choose the other user's name and send a text.
3. Confirm the receiving app shows the conversation and unread count. The sender's one tick means committed (sent), two grey ticks mean the recipient app synced it, and blue double ticks mean the recipient opened the conversation. Typing appears while the other user types and disappears after a short pause.
4. Open My Dreams, choose a finished dream, Share, Selected friends, then select the friend. Check names/avatars instead of UIDs. Confirm the friend receives a notification and a Shared dream card in the relevant chat; open it to see the image and description.
5. Save the same sharing selection again; it must not create duplicate messages. A legacy share can be delivered to the inbox by re-saving it once. Change the dream to Private and verify the other account can no longer open that card.
6. Publish a finished dream as Public. The other user's Home friend avatar should have a color ring and diagonal Zzzz. Tap the avatar, allow the image to load, and return. The marker clears after all unseen public dreams from that friend are viewed; other viewers' markers remain independent. Publishing another dream or making a private dream public again creates a new unseen version.

## Behavior and boundaries

Chat is one-to-one and limited to accepted friends, regardless of which direction the invitation was sent. Chat messages and share records are created by authenticated callable functions. Shared cards contain only a dream ID, not a publicly usable download URL. Current visibility is checked when opening a card. Existing cards remain when their dream is withdrawn, but their content is inaccessible unless access is restored. FCM pushes contain only a generic notification and conversation routing metadata, not chat text or dream details. Push is best effort; the inbox itself is realtime and does not depend on push.

Public dreams do not expire after 24 hours; per-viewer publication receipts are stored in Firestore. Stories use the existing image generation output. Group chats, video generation, additional media attachments, background delivery receipts, and encrypted messaging beyond Firebase's transport/storage are not included.

## Local backend checks

Run from repo root:
```sh
node --test functions/chat-utils.test.js functions/chat.test.js functions/character-references.test.js
```

These use Node's built-in test runner and an in-memory transaction mock. They verify backend behavior, not actual deployed Firestore rules, FCM delivery, or Flutter rendering.
