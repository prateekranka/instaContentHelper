# PR #49 phone test fixes

30 November 2026.

## Failure modes

- Today fails if the request field, keyboard, or Make button is missing. It fails if the keyboard covers Make or Done loses the request.
- The saved plan check fails if the native share sheet cannot open or close, or if Your Reel does not return.
- Delivery fails if the fixture starts in the wrong state or the preview cannot close. Instagram cancellation fails if the video sheet cannot open or close, if delivery does not return, or if Posted changes from Pending.
- WhatsApp fails if the sample draft or Send is missing, the keyboard covers Send, or Brand told changes from Pending. The test records a post only in its sample fixture and leaves Send untouched.

## Setup

Use TesterArmy e2e 0.15.2 with Agent Device 0.21.42. Use the installed signed Mira debug build on Bobby’s iPhone 16 Pro. Run the phone setup script with the private signing environment and a separate runner session.

Set `MIRA_E2E_INSTALL=0`, `MIRA_E2E_BUNDLE=com.prateekranka.creatorcontenthelper`, and `MIRA_E2E_DEVICE=Bobby’s`. Set `MIRA_E2E_FIXTURE_SESSION=mira-t2-phone-t23e` for a fresh sample session per scenario. Leave the D2 fixture endpoint unset. The saved plan check uses a real saved plan in read-only mode. Set `MIRA_E2E_PHONE_REEL` to select it by title, or let the test select the first plan that is ready to film or planning shots.

Run each command once with `--workers 1 --retries 0 --max-failures 1` and its own private output directory.

```sh
npx e2e run --config e2e.mira-live-journey.config.ts --grep '^1 Today keyboard only keeps the request and the Make button reachable$'
npx e2e run --config e2e.mira-live-journey.config.ts --grep '^Smoke opens and cancels the share sheet for a saved Reel$'
npx e2e run --config e2e.mira.config.ts --grep '^E4 Instagram share sheet can close with the tracker still pending$'
npx e2e run --config e2e.mira.config.ts --grep '^E4 WhatsApp keeps Send above the keyboard and leaves the brand tracker pending$'
```

## Installed iPhone results

Each scenario ran once. Times are IST. The four attempts gave partial phone evidence. The one-run limit left the final corrections unverified on the phone.

| Scenario | Time | Result |
| --- | --- | --- |
| Today keyboard | 13:57:23–13:57:58 | Found the request field. The Make button in the card used the card’s ID before focus. The test now uses the exact button name in the card and checks the pinned button by ID after focus. |
| Saved-plan share | 13:58:22–13:59:27 | Opened All Reels. The row selector missed the approved plan in view. The test now accepts both eligible stages and scrolls before it checks the match. |
| Instagram | 13:59:34–14:02:17 | Joined the sample clips, closed the preview, and opened and closed the video share sheet. The return assertion looked for Save to Photos above the viewport. The test now checks Your Reel and the post confirmation control. The attempt stopped before checking Posted. |
| WhatsApp | 14:02:34–14:06:11 | Closed the video sheet, verified the delivery return, and opened the sample WhatsApp draft. The driver failed to enter the formatted sample number. The test now waits for the keyboard and enters digits only, then checks that the field retains the full number. The attempt stopped before checking Send or Brand told. |

The previous phone round passed focused harness checks for all four paths. Those checks ran outside this branch. This round used the available physical phone.

The selected scenarios made zero live text or picture requests. The video share sheets closed without selecting a destination. The post confirmation used a sample Reel. The test left Send untouched.
