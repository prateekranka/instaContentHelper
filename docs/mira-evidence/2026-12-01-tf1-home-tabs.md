# Mira TF1 Home and tabs

Branch `claude/mira-tf1-home-tabs` starts at `186da275118029fed32eb59a17af27052efa8d3b`

## Changes

- Home, My Brand and Profile are the three root tabs
- My Brand shows Deals with one button: Paste a brand brief or Continue brief
- The brief editor keeps typed text, offers the consent-gated reader and can save the same text as a Reel locally
- Home deal cards and the shared brief inbox select My Brand and bring its Deals section into view
- Profile keeps its controls and saves changes on edit, exit and background
- Home puts How you're doing and Mira noticed above the idea and work
- Home offers the three most recently updated unfinished Reels
- See all lists unfinished Reels, with an Archived filter
- My Brand All Reels also includes completed Reels and empty drafts
- Both lists use the same Reel actions, with confirmation for deletion and Undo for archive
- Instagram Insights can label recent Reels, Carousels and Photos in What worked
- Older responses without the optional type still show their post cards and keep their action

## Saved work

Legacy `deals` navigation reopens My Brand at Deals after restart and keeps the saved Reel paths
Profile keeps the last saved Reel tab so a relaunch can still resume work
Deletion waits for confirmed cancellation of pending generation and idea-card jobs
If a delivery request is active or interrupted, Mira keeps the Reel so the request can finish or reconnect
Archive and Undo preserve the Reel contents and update time

## Review scope

Astra reviewed navigation restore, consent, Reel deletion and archive, and the type changes
The branch includes the shared navigation, store and test changes required by TF1
Lane E's edit and delivery implementations and lane G's history implementations stay outside this change

## Fixture round

Use the two Sim Guard pool iPhones and a Debug simulator app
Take the simulator leases through `scripts/mira-sim-pair.sh`
Each shard uses a separate fixture session and a local HTTPS test server

```sh
python3 scripts/check-agent-rules.py
python3 scripts/prove-agent-rules.py
python3 scripts/check-state-machine-doc.py
deno task ci:backend
npm ci --ignore-scripts
scripts/mira-sim-pair.sh --app "$TF1_APP" --tag @tf1,@core
```

The run directory is `~/scratch/mira-tf-20261201/TF1`
The failure modes are in `failure-modes.md`
The deferred Instagram deployment command is in `live-steps.md`

## Builder results on 1 Dec 2026

All times use IST

| Check | Result | Time |
| --- | --- | --- |
| Backend type check | Passed with `deno task ci:backend` | 10:50:12–10:50:13 |
| Source rules and state tables | 8 rules passed, 19 historical reproductions rejected, 26 state tables matched | Before push |
| Verification Debug build | Xcode 27.2 passed with zero errors and one existing warning | 11:08:54–11:09:24 |
| `@tf1,@core` pair | 27 passed and 6 failed | 11:09:47–11:24:01 |
| Six-scenario fixture rerun on the same app | 5 passed and 1 failed | 11:24:20–11:27:44 |
| Final Reel-row gesture rerun on the same app | 1 passed | 11:28:02–11:29:24 |

All 33 unique selected scenarios passed by the end of the reruns
This includes 11 TF1 scenarios and 22 existing scenarios
The first setup round ended early while the Debug launch key for the seeded library was unavailable
The reruns corrected the Home scroll checks, native alert locator, See all tap location and explicit swipe direction
Both simulator leases and fixture runners were released

The reports are under `repo/work/evidence/mira-sim-pair/`
The merged result index is `evidence/final-sim-results.json`
The five requested views and the extra Home insights frame are under `shots/`
Each PNG is 402 × 874
The 34-second recording shows Home, See all and Select
The GitHub attachment download matched the uploaded bytes

The physical iPhone, signed share-extension handoff, VoiceOver operation and live Instagram result remain unverified
Live AI use was zero text requests and zero pictures

## Independent review on 1 Dec 2026

The review started at `ce41b06` on PR #62

- Deals now opens one saved brief. The same button reads **Paste a brand brief** or **Continue brief**. She can ask Mira to read it or save it as a Reel without AI
- The editor keeps her text after she closes it or restarts the app. Creating a Reel consumes the draft once
- Leaving Deals keeps the saved My Brand Reel hidden until she returns to that tab. Home keeps its tab bar
- An unknown legacy request keeps its Reel if the current account cannot confirm the request stopped. Bulk Delete rechecks pending work and writes one final notebook snapshot. An active local clip import or export keeps its Reel
- Home uses one empty-state heading. The order test reads the headings in one downward pass. The Reel list fixture uses a different storage order from its display order

The first full review run had 34 passes and two failures. One exposed a hidden Home tab bar after a legacy restore. The other used a swipe option unavailable in the locked runner. Both corrections passed together on the next build

The film shows the two button states, the editor and the review of a fixture brief

https://github.com/user-attachments/assets/134aa4b5-6e5e-463d-ba89-18ff54363558

The corrected Debug build passed at 11:58:49 IST with one existing SwiftUI closure warning. All eight source rules passed, all 19 historical reproductions were rejected and all 26 state tables matched. The backend type check passed

The final uninterrupted `@tf1,@core` round ran from 12:02:49 to 12:16:09 IST. All 36 scenarios passed with zero skips. Both Sim Guard iPhones were released. The review used zero live text requests and zero pictures

Four P2 issues remain. A finished Reel can leave unreferenced media on disk. The app fixture supplies post types directly. A partial Graph field rejection can suppress labels. My Brand can show the interview action above the single Deals action. Device accessibility, long-video peak memory, signed sharing, and live Instagram remain unverified

## Empty brand brief repair on 1 Dec 2026

Opening the editor leaves the notebook alone. The editor shows **Cancel** while the field is empty or contains only whitespace. Real text keeps the draft and changes the button to **Close**. At startup, Mira removes a stored blank draft without changing saved deals.

The TesterArmy recording shows Cancel, Continue brief after saving text, the same text after restart, and Paste a brand brief after clearing the field.

https://github.com/user-attachments/assets/1f73553a-0df0-4ed8-9695-031cf894c659
