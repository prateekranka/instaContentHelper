# Ghost Reel evidence

Mira previews a Home pick as soon as its text and shot plan arrive. The preview plays the ordered shots for their planned durations. It shows the opening line and planned on-screen text. Use the existing Make this one action to accept the pick and open Your words.

The filming plan and Add the clips step have a compact Ghost Reel strip. Its count uses readable clips assigned to the current shot plan. An unfilmed slot uses its picture or the existing drawing. A clip fills its assigned slot when it is available. Reduce Motion keeps still images in place and fades between shots.

## Pick and picture contract

`MiraPickState` is an in-memory state machine. A Home action calls `startPick`. The server enqueues the job in its start branch and runs queued work in the request cycle. The E5 Daily Note has its own operation. The checked-in source contains no nightly pick schedule.

A normal live pick response omits D2 pictures. The existing D2 status opt-in can claim image slots and start paid generation. The Home preview reads pictures when already present in the job response or local request state. It uses the shot drawings otherwise. The prepared-pick fixture supplies existing pictures on the ordinary response and checks that Home sends zero picture opt-ins. Current Reel picture requests keep their existing entry points. [D2 server contract](2026-11-27-phase-d2-server.md) · [Pick state](../state-machines.md#mirapickstate)

Ghost Reel builds on the phone with SwiftUI and AVPlayer. Decoded pictures stay in memory. Existing jobs, shot plans, clip assignments and media remain the sources of truth.

## Reproduce the simulator round

Build the scheme `CreatorContentOS` for the generic iOS Simulator with the project bundle IDs. Use the local Debug app path with the existing pair script.

```sh
npm ci --ignore-scripts
python3 scripts/check-agent-rules.py
python3 scripts/prove-agent-rules.py
python3 scripts/check-state-machine-doc.py
scripts/mira-sim-pair.sh --app "$APP" --tag @ghost,@core
```

The fixture cases cover a prepared Home pick, a match for one of three shots, an older Reel with no pictures, and the preview under the Reduce Motion policy. The older Reel includes saved filmed marks to show that the count comes from matched media. The Reduce Motion case selects the same playback policy with a Debug fixture flag.

The full-screen player has no tab bar. The existing tab bar is visible on the filming-plan and Add the clips host steps. Their navigation is shared with other lanes.

## Run notes

The initial Debug build reported two Swift diagnostics in the new player. The corrected build passed. The first pair recorded six passes and five locator failures. Moving preview children affected the Home query. The device snapshot also included the strip behind the full-screen player. The play controls now expose a single target. The core case scrolls to Audio after the new strip. A later launch stopped before the tests because it read a fixture log before the fixture created it. The pair script now creates the log before launching the fixture.

The next pair confirmed all seven existing core scenarios. The setup fix let both fixture servers start. TesterArmy still included the underlying images and Home hook in its full-screen snapshot. The player now identifies its own frames and text so each assertion selects one foreground element.

## Verified round

- Debug simulator build passed on Xcode 27.2 with the project bundle IDs from 17:32:47 to 17:33:00 IST. The runtime report identifies clean source commit `781603816c2f5041811e46de08d3001c9729faac`.
- TesterArmy 0.15.2 ran `@ghost,@core` on Sim Guard iPhone 2 (iPhone 18 Pro, iOS 27.2) from 18:42:05 to 18:50:11 IST. **11 passed, 0 failed, 0 skipped.** The pair script took 584 seconds including setup. It shut down iPhone 2 and released its lease. iPhone 1 was already booted without an available lane lease, so the final run used the script's single-device mode.
- Seven core cases passed. The four Ghost Reel cases covered Home playback and the approval path, one real clip between two ghosts, the drawn fallback, and still frames with fades.
- Source checks passed all eight rules. The proof rejected 19 historical violations. The state-machine check matched 26 enums and 137 cases.
- The lane kept nine screenshots and an 18.07-second recording. The matched-clip screenshot uses a frame from the passing recording after the movie had drawn its first frame. The movie shows blue because the bundled clip is a solid-color fixture.
- The phone round, iPhone 15 Pro playback performance, and live Home picture delivery remain unverified. Fixture requests made zero live AI calls.
