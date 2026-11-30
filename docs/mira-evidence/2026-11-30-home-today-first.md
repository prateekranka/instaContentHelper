# Today's Reel on Home

30 November 2026 IST. Bobby's review replaces the earlier Home order on draft PR #53.

## Behavior

- Empty Home shows the question, request field, chips, and **Make today's Reel** from main. It hides the bottom box so there is one clear place to start.
- Home with Reels in progress shows the existing Continue cards in the order from main. The bottom box says **What can you shoot for today's Reel?**. Its accessible name matches the placeholder.
- The bottom box submits the typed request through the same action as **Make today's Reel**. The existing permission checks, single active pick, job limits, wait status, and result govern both controls.
- Home keeps the draft when permission prevents dispatch. The bottom box cannot send an empty request or start a second pick while one is running. Switching tabs keeps the current pick in the Home session.
- A Home feed with only deals keeps the layout from main and uses the bottom box. My Brand keeps **Ask Mira for a Reel idea**.
- The three-card flow remains available through Profile → Plan step by step → Compare three ideas.

## Verification

The Debug app built in Xcode 27.2 with the project bundle IDs. All eight source rules passed. The rule proof rejected 19 historical violations. The state tables matched all 26 Swift enums and 137 cases.

| Check | Time on 30 November 2026 IST | Result |
| --- | --- | --- |
| Debug simulator build | 10:46:22–10:48:20 | Passed |
| Focused Home scenarios | 10:48:33–10:52:06 | 3 passed |
| First two-iPhone round | 10:52:22–11:18:43 | 39 passed, 18 failed, 1 skipped |
| Live Archive locator | 11:21:42–11:23:25 | 1 passed |
| Rerun of failed cases | 11:23:40–11:32:57 | 17 passed, 1 failed |
| Live Insights locators | 11:34:23–11:36:29 | 1 passed |
| Corrected Insights case | 11:36:55–11:38:57 | 1 passed |
| Full tagged round on iPhone 2 | 12:20:37–13:20:43 | 57 passed, 0 failed, 1 skipped |

In the first paired round, the launcher exited and the fixture servers stopped. Seventeen cases lost their fixture connection. The Archive check matched two buttons. The corrected test archives the Deals sample before creating a separate Home sample. The remaining Insights failure looked for Saves below the viewport. The corrected test scrolls to each metric before checking its exact text.

TesterArmy 0.15.2 ran the full selection on Sim Guard iPhone 2 with iOS 27.2. The tests ran from 12:22:02 to 13:20:40 IST. The launcher used a local copy of the pair script with a 90-minute test limit for the single-device run. The tag selection matched the complete simulator list after the runner excluded phone-only scenarios.

The Profile Allow and Decline case requires a separate paired-account fixture. The simulator runner left that fixture off and skipped the case as expected. The tests used sample data, a local HTTPS fixture, and light appearance. Live AI usage was 0 text requests and 0 pictures.

The Home screenshots show the empty state and the in-progress state before and after the keyboard opens. The Home test sent the typed request, reached the Today result, and opened the exact saved Reel through Continue. The simulator shut down and released its lease after the run.

The phone round is pending. [Draft PR #53 and simulator recording](https://github.com/prateekranka/instaContentHelper/pull/53)
