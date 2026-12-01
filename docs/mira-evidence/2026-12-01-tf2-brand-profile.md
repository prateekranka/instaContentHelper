# TF2 My Brand and Profile

Branch `claude/mira-tf2-brand-profile` starts from TF1 merge `9bc288d56d90250da138573bcf6dd731835f6bb3`

## My Brand

- About you opens one editing screen and shows the saved name when present
- The editor uses the existing `MiraDocument.profile` fields and the ordered save path
- The existing writer reads the same profile record, including the Hindi and Hinglish writing choice
- Brand doc, Deals and All Reels follow About you
- Start the interview uses the primary style when the brand doc is empty
- Paste a brand brief uses the secondary style in that state and opens the existing brief editor
- All Reels keeps tap, swipe, long press and the existing delete confirmation
- The Reel title opens the existing rename sheet and saves the name on the same project ID

## Profile

- How you're doing and What works for you sit at the top
- The Look menu keeps the existing `mira.look` values, including `system` for Phone
- Instagram shows a tick when the insights response indicates a connected account
- AI permission shows a tick when allowed
- Turn off AI permission uses the existing decline path and the writer checks the current permission before dispatch
- The original consent explanation, voice setting, sign-in, start actions, sign-out and problem reports remain available
- Privacy policy and Terms each have an optional URL and open a Coming soon page when their URL is nil

## Verification setup

The Debug simulator app uses the verification bundle ID and no local production runtime configuration

The paired TesterArmy fixture uses HTTPS on the local fixture server with isolated saved data and consent

The writer check records the actual request and checks that the fixture receives no start after permission is turned off

The final simulator selection uses `@tf2,@brand,@reel,@deals,@home,@consent,@keep,@insights,@history,@d2,@shots`

The selection uses the changed areas and includes Smoke Keep with the local paired fixture

## Parallel lanes

- Lane E shares the AI permission presentation code in `MiraSupportingViews.swift`
- Lane G shares the Profile layout and history summary wiring in `MiraSupportingViews.swift` and `MiraHistoryViews.swift`
- Check those overlaps when the branches meet and keep the TF2 order

## Results on 1 Dec 2026

| Check | Time IST | Result |
| --- | --- | --- |
| Source rules | 19:30 and after the locator correction | 8 groups passed and 19 historical violations rejected |
| State tables | 19:30 | 26 enums and 137 cases matched |
| Final Debug build | 19:30:38 to 19:30:50 | Passed on Xcode 27.2 |
| TesterArmy pair | 19:31:08 to 19:57:13 | 52 passed and 25 failed of 77 selected |
| Failed-scenario retry | 19:58:46 to 20:15:35 | 19 passed and 6 failed of 25 retried |
| Distinct scenario results | 20:15:35 | 71 passed and 6 skipped after the allowed retry |

Both runs released both Sim Guard leases

The initial phone-only exclusion applied to both runs

The sample Smoke Keep scenario passed

The Debug app made zero live AI requests and requested zero live pictures

### Verified in the simulator

- Empty and filled My Brand show one black interview action and a secondary paste action
- About you opens with seeded values, keeps the writing picker and restores a changed name across relaunch
- Look shows Phone for the prior System setting and keeps Light and Dark across relaunch
- Privacy policy and Terms each open their own Coming soon page
- The AI permission row updates after Allow and Turn off
- Smoke Keep confirmed that consent survives relaunch and the linked Instagram fixture still shows 1,212 followers
- Rename opens from the Reel title, saves the new title and reopens the row with the original Reel ID
- Reel row swipe, long press, delete confirmation and Select passed

### Skipped after the allowed retry

| Scenario | Reason |
| --- | --- |
| TF2 writer after permission is turned off | The Home request identifier matched both the label and the textbox before a request ran |
| Today question, chips and Profile start options | The text-input driver could not verify its read-back |
| S1 B2 undo approval while filming | The scenario expected the filming approval message after tab switch and the app showed Approve your words on Home |
| S3 edit a confirmed brief | The scroll helper lost the collection view during navigation |
| M05 M06 proposal and mismatched dialogue | The test could not locate Use this |
| E2 and E3 reviewed deal to mapped shot list | The test could not locate the Home deal button at the final check |

The branch scopes the TF2 writer locator to the textbox that the failed screen showed

TesterArmy collected the corrected test without running a third attempt

Source inspection confirms the existing profile record feeds the writer and the existing consent gate checks permission before dispatch

Runtime verification of both requests in the writer scenario remains open

### Local artifacts

- Initial report under `work/evidence/mira-sim-pair/20261201T140109Z.Nl7GHj/summary.md`
- Retry report under `work/evidence/mira-sim-pair/20261201T142846Z.H9xJTS/summary.md`
- Six 402 × 874 simulator screenshots under the run directory `shots/`
- Debug result bundle and source checks under the run directory `evidence/20261201T135234Z.LciXk6/`
- Tracker item MIRA-110

The physical phone, live Instagram, live AI, release signing and future policy URLs remain unverified
