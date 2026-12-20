# Character photos and consolidated feed

Deploy from the project root after pulling:
```
flutter pub get
firebase deploy --only firestore:rules,firestore:indexes,storage,functions --project dream-logs
flutter run
```
If the feed's new indexes are still building, wait until Firestore shows Enabled.

## Behavior
- The five tabs are Home, Dream, Cast, My Dreams, Profile. Home shows up to 100 recent public dreams and 100 recent dreams shared directly with the signed-in user, with text search over the loaded results. There is no recommendation engine yet.
- Profile > My Character uses the existing dreamPhotos collection; old photos are retained. Existing share flags are retained. Explicitly mark chosen photos as default (legacy photos have no default flag).
- New photos start private and non-default. Default status and friend permission are independent. For friends, only photos with permission are selectable. The owner can use private photos.
- Me starts selected; tap to deselect. Adding a photo while creating a dream selects Me and the newly added photo for that dream. Tap a photo to override the defaults, or Use defaults to reset. Tap the star on your own reference photos to change the permanent default.
- Generation checks the current friendship and permission and resolves defaults server-side. Multiple defaults are grouped by character in the prompt; an explicit override replaces defaults for that character. Regeneration copies overrides; if access was revoked, generation fails rather than silently using another photo. The limit is 16 total reference photos; supported uploads are PNG/JPEG/WebP under 10 MB.
- Character photo storage is owner-only; the callable getCharacterPhoto authenticates friend access. No new download URL is saved in the library. Legacy photos already had download URLs, so previously obtained URLs remain a separate migration/revocation concern. Existing generated images or copies cannot be recalled by turning permission off.
- Older app versions should be upgraded after deploying; new photos have no URL field. Dream Movie is still not connected.

## Verification
```
node --test functions/character-references.test.js
flutter test test/character_navigation_test.dart
```
On two devices: set two defaults, allow one for friends, add an approved alternate, and check that each friend sees only approved photos. Check both invite directions. Choose the alternate on the other account, then revoke it in Profile. A subsequent generation using that explicit override must fail. Test a non-friend cannot read another user's character photo metadata or retrieve it through the callable. Test public/private/friends visibility in Home with two accounts. 
