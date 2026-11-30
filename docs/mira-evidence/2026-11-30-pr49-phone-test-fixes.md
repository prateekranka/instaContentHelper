# PR #49 phone test fixes

30 November 2026.

## Failure modes

- Today fails if the request field, keyboard, or Make button is missing. It fails if the keyboard covers Make or Done loses the request.
- The saved plan check fails if the native share sheet cannot open or close, or if Your Reel does not return.
- Delivery fails if the fixture starts in the wrong state or the preview cannot close. Instagram cancellation fails if the video sheet cannot open or close, if delivery does not return, or if Posted changes from Pending.
- WhatsApp fails if the sample draft or Send is missing, the keyboard covers Send, or Brand told changes from Pending. The test records a post only in its sample fixture and leaves Send untouched.

## Setup

Use TesterArmy e2e 0.15.2 with Agent Device 0.21.42. Use the installed signed Mira debug build on Bobby’s iPhone 16 Pro. Run the phone setup script with the private signing environment and a separate runner session.

Set `MIRA_E2E_INSTALL=0`, `MIRA_E2E_BUNDLE=com.prateekranka.creatorcontenthelper`, and `MIRA_E2E_DEVICE=Bobby’s`. Part 2 used `MIRA_E2E_FIXTURE_SESSION=mira-t2-phone-t23e-part2` with a fresh sample session for each attempt. Leave the D2 fixture endpoint unset. The saved plan check uses a real saved plan in read-only mode. Set `MIRA_E2E_PHONE_REEL` to select it by title, or let the test select the first plan that is ready to film or planning shots.

Run each command with `--workers 1 --retries 0 --max-failures 1` and its own private output directory.

```sh
npx e2e run --config e2e.mira-live-journey.config.ts --grep '^1 Today keyboard only keeps the request and the Make button reachable$'
npx e2e run --config e2e.mira-live-journey.config.ts --grep '^Smoke opens and cancels the share sheet for a saved Reel$'
npx e2e run --config e2e.mira.config.ts --grep '^E4 Instagram share sheet can close with the tracker still pending$'
npx e2e run --config e2e.mira.config.ts --grep '^E4 WhatsApp keeps Send above the keyboard and leaves the brand tracker pending$'
```

## Part 1 results

Each scenario ran once on the installed iPhone build. Times are IST. The four attempts gave partial phone evidence. The one-run limit left the final corrections unverified on the phone.

| Scenario | Time | Result |
| --- | --- | --- |
| Today keyboard | 13:57:23–13:57:58 | Found the request field. The Make button in the card used the card’s ID before focus. The test now uses the exact button name in the card and checks the pinned button by ID after focus. |
| Saved-plan share | 13:58:22–13:59:27 | Opened All Reels. The row selector missed the approved plan in view. The test now accepts both eligible stages and scrolls before it checks the match. |
| Instagram | 13:59:34–14:02:17 | Joined the sample clips, closed the preview, and opened and closed the video share sheet. The return assertion looked for Save to Photos above the viewport. The test now checks Your Reel and the post confirmation control. The attempt stopped before checking Posted. |
| WhatsApp | 14:02:34–14:06:11 | Closed the video sheet, verified the delivery return, and opened the sample WhatsApp draft. The driver failed to enter the formatted sample number. The test now waits for the keyboard and enters digits only, then checks that the field retains the full number. The attempt stopped before checking Send or Brand told. |

The previous phone round passed focused harness checks for all four paths. Those checks ran outside this branch. This round used the available physical phone.

The selected scenarios made zero live text or picture requests. The video share sheets closed without selecting a destination. The post confirmation used a sample Reel. The test left Send untouched.

## Part 2 individual runs

Bobby’s iPhone 16 Pro ran Mira 1.0, build `2026081102`. Times are IST.

| Check | Attempt | Time | Result |
| --- | --- | --- | --- |
| Today keyboard | 1 | 14:21:09–14:22:40 | Test fault. The 10 min chip was under the pinned Make button. The runner tapped Make and opened a local sample idea. |
| Today keyboard | 2 | 14:23:19–14:24:54 | Pass. The test moved the chip above Make and found exactly one control. Done kept the request. The chip updated it and closed the keyboard. |
| Saved-plan share | 1 | 14:24:59–14:26:55 | Test fault. The runner tapped the status bar above the share sheet. The sheet stayed open. |
| Saved-plan share | 2 | 14:27:17–14:28:49 | Pass. The test found one dismissal region and tapped its dimmed area below the sheet. Your Reel returned. |
| Instagram delivery | 1 | 14:28:54–14:31:44 | Pass. The sample preview and video share sheet closed. Posted stayed Pending. |
| WhatsApp draft | 1 | 14:31:49–14:35:53 | Pass. The sample number stayed in the field. Send was enabled above the keyboard. Brand told stayed Pending. |

## First consecutive round

Today and saved-plan share passed again. Instagram and WhatsApp stopped at the preview. Each found one Close button, but an iOS notification banner covered it.

| Check | Time | Result |
| --- | --- | --- |
| Today keyboard | 14:36:04–14:37:39 | Pass |
| Saved-plan share | 14:37:40–14:39:10 | Pass |
| Instagram delivery | 14:39:11–14:41:10 | Test fault. An iOS banner covered Close. |
| WhatsApp draft | 14:41:14–14:43:10 | Test fault. An iOS banner covered Close. |

The Instagram diagnostic run at 14:43:46–14:45:30 found that a swipe beginning on Close could close the preview itself. The revised test swipes from the preview title. It then checks that the player is still visible, finds exactly one Close button within the preview, taps it, and requires the player to disappear.

## Corrected consecutive round

TesterArmy passed all four checks in order on the installed build.

| Check | Time (IST) | Verified on the phone |
| --- | --- | --- |
| Today keyboard | 14:45:53–14:47:28 | Make stayed reachable above the keyboard. Done kept the request. The 10 min chip updated the request and closed the keyboard. |
| Saved-plan share | 14:47:30–14:49:00 | The native text share sheet opened and closed. Your Reel returned. |
| Instagram delivery | 14:49:01–14:51:59 | Close dismissed the sample preview. The video share sheet closed and delivery returned. Posted stayed Pending. |
| WhatsApp draft | 14:52:00–14:56:13 | Close dismissed the preview. The sample number stayed in the draft. Send was enabled above the keyboard. Brand told stayed Pending. |

Both corrected preview screenshots show Close unobstructed. The phone reports, runner log, and screenshots are in the private run proof.

The round used zero live text or picture requests. It posted nothing and sent nothing. Tracker changes used only the sample Reel. Photos and Settings were untouched.

At 14:56:21 IST, CoreDevice reported the same installed Mira build and relaunched it with Bobby’s library. The phone claim and runner counts were zero, and the task daemon was stopped.

TesterArmy collected all nine configurations. Both agent-rule scripts passed.
