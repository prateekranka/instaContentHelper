# Ghost Reel evidence

Mira previews a Home pick as soon as its text and shot plan arrive. The preview plays the ordered shots for their planned durations. It shows the opening line and planned on-screen text. Use the existing Make this one action to accept the pick and open Your words.

The filming plan and Add the clips step have a compact Ghost Reel strip. Its count uses assigned local clips with a playable video track. The full-screen player exposes the clip to VoiceOver after AVFoundation can display a decoded frame. An unfilmed slot uses its picture or the existing drawing. A clip fills its assigned slot when it is available. Reduce Motion keeps still images in place and fades between shots.

## Pick and picture contract

`MiraPickState` is an in-memory state machine. A Home action calls `startPick`. The server enqueues the job in its start branch and runs queued work in the request cycle. The E5 Daily Note has its own operation. The checked-in source contains no nightly pick schedule.

A normal live pick response omits D2 pictures. The existing D2 status opt-in can claim image slots and start paid generation. The ready Home pick holds the picture replies for its own job. Accepting the pick passes them to the saved Reel’s existing picture state. Replacing the pick releases its URLs. It uses the shot drawings otherwise. The prepared-pick fixture supplies existing pictures on the ordinary response and checks that Home sends zero picture opt-ins. Current Reel picture requests keep their existing entry points. [D2 server contract](2026-11-27-phase-d2-server.md) · [Pick state](../state-machines.md#mirapickstate)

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

The fixture cases cover two distinct prepared pictures, a persisted clip between two unfilmed shots, a one-shot replay, drawn pictures and Reduce Motion. The scenarios check pixels from the running app. The sample movie changes from blue to teal. The older Reel includes saved filmed marks to check that only playable, assigned clips count. The Reduce Motion case selects the playback policy with a Debug fixture flag.

The Home Reel path hides the tab bar during Words, the filming plan, filming and Add the clips. The filming plan keeps its main action visible. My Brand retains its separate project editor. On the ready Home card, Ask Mira handles a request for another idea.

## Run notes

The initial Debug build reported two Swift diagnostics in the new player. The corrected build passed. The first pair recorded six passes and five locator failures. Moving preview children affected the Home query. The device snapshot also included the strip behind the full-screen player. The play controls now expose a single target. The core case scrolls to Audio after the new strip. A later launch stopped before the tests because it read a fixture log before the fixture created it. The pair script now creates the log before launching the fixture.

The next pair confirmed all seven existing core scenarios. The setup fix let both fixture servers start. TesterArmy still included the underlying images and Home hook in its full-screen snapshot. The player now identifies its own frames and text so each assertion selects one foreground element.

## Original build-lane round

- Debug simulator build passed on Xcode 27.2 with the project bundle IDs from 17:32:47 to 17:33:00 IST. The runtime report identifies clean source commit `781603816c2f5041811e46de08d3001c9729faac`.
- TesterArmy 0.15.2 ran `@ghost,@core` on Sim Guard iPhone 2 (iPhone 18 Pro, iOS 27.2) from 18:42:05 to 18:50:11 IST. **11 passed, 0 failed, 0 skipped.** The pair script took 584 seconds including setup. It shut down iPhone 2 and released its lease. iPhone 1 was already booted without an available lane lease, so the final run used the script's single-device mode.
- Seven core cases passed. The four Ghost Reel cases covered Home playback and the approval path, one real clip between two ghosts, the drawn fallback, and still frames with fades.
- Source checks passed all eight rules. The proof rejected 19 historical violations. The state-machine check matched 26 enums and 137 cases.
- The lane kept nine screenshots and an 18.07-second recording. The matched-clip screenshot uses a frame from the passing recording after the movie had drawn its first frame. The movie shows blue because the bundled clip is a solid-color fixture.
- The phone round, iPhone 15 Pro playback performance, and live Home picture delivery remain unverified. Fixture requests made zero live AI calls.

## Shared files in the review repair

- `MiraRootView.swift`, `MiraProjectView.swift` and `MiraStoryboardView.swift` control the Home Reel route, the editing controls and the filming action.
- `MiraStore.swift`, `MiraPickState.swift` and `MiraAIRequest.swift` hold ready pictures with the current pick and transfer them on acceptance. The state table describes the transfer.
- `DebugLaunchConfiguration.swift`, `MiraGenerationService.swift`, `MiraPersistence.swift`, `MiraDeliveryFixture.swift` and the existing `E4FixtureShort.mp4` supply an isolated one-shot sample with changing video frames.
- The fixture server, sample journey and pair runner supply distinct prepared images and inspect screenshots. The shared E2E helper and live journey use the revised native navigation and Ask Mira controls. The live suite was changed in source only.

## Independent review on 30 November 2026

The review found seven P1 issues and repaired all seven. They affected the Home and filming actions, video readiness, one-shot replay and what the tests could prove. Two P2 fixes limit image memory use and discard skipped pick pictures. One P2 remains for lane B. An imported clip or an unlinked deal can show an extra menu in Add the clips.

- Source and test commit `9cea15b37105a923e54004286ce448164832555f` passed the Debug simulator build from 20:29:22 to 20:29:35 IST. Xcode reported zero errors and one warning.
- The first independent simulator run passed 11 of 14 cases. After the tab locator and one-shot fixture corrections, all three previously failing cases passed from 20:38:01 to 20:40:14 IST.
- The full TesterArmy `@ghost,@core` run on Sim Guard iPhone 2 passed **14 of 14** from **20:41:20 to 20:50:41 IST**. Every case passed on its first attempt. The runner took 624 seconds including setup and released its lease.
- Playback checks saw two different prepared images in order on Home and in the full-screen player. After relaunch they saw a matched clip change color between two unfilmed shots. In the one-shot case they saw both colors again after Play again. The Reduce Motion fixture checked the drawn outline and the fade.
- All eight source rules passed. The historical proof rejected 19 violations. The state tables matched 26 enums and 137 cases. The simulator used fixtures and made zero live AI calls.
- An 18.13-second recording shows the Home card, the full-screen player, Add the clips, a drawing and a playing clip. It uses synthetic images and video. [Review recording](https://github.com/user-attachments/assets/000f63a5-0925-4d91-91e2-479c4516df17)
- Physical iPhone 15 Pro memory use and playback on a long movie, the system Reduce Motion switch, and production delivery of Home pictures before acceptance remain unverified.
