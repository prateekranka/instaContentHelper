# Mira TF1 Home and tabs

Branch `claude/mira-tf1-home-tabs` starts at `186da275118029fed32eb59a17af27052efa8d3b`

## Changes

- Home, My Brand and Profile are the three root tabs
- My Brand shows Deals and keeps its separate brief reader and paste-to-Reel flow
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

Legacy `deals` navigation opens My Brand at Deals and keeps the saved Reel paths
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

## Results on 1 Dec 2026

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
