# Edit by talking

Lane E uses main at `186da27`, with Ghost Reel, Find my clips, Camera and Instagram history merged. The edit consumes the approved shot list and the local trim from each assigned clip.

## Local source changes

- **Make my Reel** makes three 1080 × 1920 versions. Each has its own hook and pace. Each uses a different opening when three distinct shots are available.
- The first preview is the recommended version with one reason. Swipe to see the other versions. Ask Mira accepts typed or spoken words. Undo restores the last edit to the visible version. **Use this one** saves that video and its cover and opens the existing delivery step.
- AVFoundation renders cuts, audio, captions, hook and zoom on the iPhone. Sound Analysis detects music and local audio timing estimates its beats. Speech supplies timed words when local recognition is available. Vision scores frames for the cover and the punch-in. The editor uses Core Image for overlays.
- The store holds the source recipe and its render ID during review. It accepts only the matching selection through the existing asynchronous snapshot path. Old exports still open. A brand overlay fix can render the chosen edit with the new text.
- The share sheet and brand note still use the existing flow. Mira saves the cover as a local JPEG for preview. Instagram controls which frame appears on Instagram.

## AI data and cost

Before Lane E, Mira did not rank rendered edit options or translate Ask Mira messages into edit operations. After Lane E, the existing authenticated `mira-generation` endpoint adds two text operations.

| Operation | Text sent | Result |
| --- | --- | --- |
| `editRank` | Three openings, hooks, paces and permitted history notes or What worked evidence | Best version ID and one short reason |
| `editRequest` | Ask Mira words, shot labels and current edit settings | Allowlisted pace, captions, opening and emphasis operations |

What worked uses the existing insights source. It fetches the latest ten posts and returns up to five with ranked results. When permission or evidence is unavailable, Mira can show a reason about the edit. The rank prompt rejects numeric claims and asks the model to use only the evidence supplied. The API never accepts media, frame data or clip transcripts for these operations.

Expected cost is **one text call per three-version review plus one per submitted edit request**. Swipes, Undo, local rendering and Use this one add zero calls. Demo or offline editing can use zero calls. Each dispatch has a 25-second provider deadline and up to 1,500 output tokens. Edit job failures do not automatically dispatch another provider call. Provider billing depends on the configured model and the input and output token counts. Each edit job sends zero images.

The OpenAI data change requires Bobby's review before release. Deploy only `mira-generation` from the approved checkout. Lane E needs no migration or provider setting change.

## Part 1 failure and repair

Part 1 showed Try again when export failed. The Debug console reproduced `AVFoundationErrorDomain -11821` (Cannot Decode), with underlying `NSOSStatusErrorDomain -16977`. The trace showed a decoder restart when a single composition track switched from a landscape clip to portrait clips. VideoToolbox then returned a bad-data error. The older Join Reel reports show an `IOSurfaceCreate` crash in the Core Animation compositor.

Lane E now uses one video track per segment and declares supported pixel formats as an array. The TesterArmy `@edit` scenario uses the real renderer with bundled clips. The Debug `MCO_QA_EDIT` option seeds a sample Reel without a linked deal so the test can reach Share directly. Real brand Reels still pass through the brief check. [Apple's compositor format contract](https://developer.apple.com/documentation/avfoundation/avvideocompositing/sourcepixelbufferattributes)

The three rendered files measured 11.47, 10.57 and 8.87 seconds at 1080 × 1920 and 30 frames per second. Each had a different decoded first two seconds and a 1080 × 1920 JPEG cover.

## Verification

| Check | Observed result |
| --- | --- |
| Source rules and state tables | Eight rules passed. The proof rejected 19 historical violations. The state check matched 26 enums and 137 cases. |
| Backend type checks | `deno task ci:backend` passed. |
| Standalone Swift build | Replaced an app-only blank-string helper in `MiraStore` with the existing Core whitespace cleanup and an empty check. The standalone Core build passed with a macOS 14 target. |
| Debug simulator build | Xcode 27.2 passed from 09:17:22 to 09:17:50 IST on 1 Dec 2026. The verification build with the camera fixture bundle ID passed from 09:32:14 to 09:32:23 IST. |
| TesterArmy `@edit,@core` | 23 distinct cases passed across the paired run and focused retest. Zero failures or skips remained. |
| Live AI | Zero text calls and zero images in the build lane. |

The paired run used both Sim Guard iPhones from 09:18:13 to 09:31:52 IST. It passed 19 cases, including the full edit review. Camera required the verification app bundle ID. The first Ghost screenshot sampled the player before its clip frame appeared. Two E6 cases timed out on an accessibility read after relaunch.

The retest used the verification build on Sim Guard iPhone 2 from 09:32:45 to 09:38:53 IST. All four prior failures and the edit review passed. The Ghost test waits for the first blue frame before it checks the green frame. TesterArmy used 0.15.2 with Agent Device 0.21.42. The launcher released both leases and restored the keyboard settings.

## Phone-only checks

- Render and reopen a Reel with real Photos and camera clips. Use a mix of portrait and landscape sources. Check the first two seconds, pace, audio, and saved cover for all three versions.
- Check beat cuts with music and pause cuts with speech. Check word-by-word captions and the punch-in while speaking. Use the Ask Mira microphone, send the request, and undo the new version.
- Check the live ranking reason with E6 guidance. Check the permitted What worked fallback with a separate eligible Reel. Check the live edit plan and the text-call count after the approved deploy.
- Use the existing Instagram share sheet and WhatsApp note with a brand Reel. Stop before posting or sending.
