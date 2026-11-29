# Home starts with Today

30 November 2026, IST. Tested revision `4f3e752bea4751ba098291107436adfa29dffe26`.

## Results

The full two-simulator run recorded **42 passed, 0 failed, 0 skipped** from 03:11:08 to 03:34:34 IST (23 min 26 s).

| Sim Guard iPhone | Passed | Failed | Skipped |
| --- | ---: | ---: | ---: |
| 1 | 21 | 0 | 0 |
| 2 | 21 | 0 | 0 |

All eight source rules passed. Their proof rejected 19 historical source errors. The state-machine table check found zero mismatches.

The two-shard report and per-scenario artifacts are in `work/evidence/mira-sim-pair/20261129T214108Z.p3Kwtx/`.

## Home behavior

- The question, request field, chips, and **Make today's Reel** appear before the other Home cards.
- The Make button stays in the page when the keyboard opens. All five chips stay clear of the button.
- Continue opens the saved Reel. Returning to Home keeps the unsent request.
- Home makes one pick through its existing action. The Make button is disabled while that request runs. The test verifies one progress control and one request start.
- Compare three ideas still opens the existing three-card flow in Profile. The simulator tests cover all three cards and reopening a waiting batch.
- The existing AI permission recovery appears next to the Home action.

## Simulator method

The Debug build used Xcode 27.2 (27B52) and the project bundle IDs. Both Sim Guard iPhones ran iOS 27.2 in light appearance. The run used TesterArmy 0.15.2, Mobile 0.9.2, and Agent Device 0.21.42.

```sh
scripts/mira-sim-pair.sh --app "$APP" --tag @home,@core
```

The Home selection covers the changed Home layout and the core journeys. The pair script excludes phone-only cases. Each simulator uses its own sample library, runner, and local HTTPS fixture. Live AI usage was 0 text requests and 0 pictures.

The pair script's default bundle ID override gave the app and share extension the same ID. The simulator rejected that install. Building with the project IDs and passing the app with `--app` fixed the setup.

Live locator checks confirmed that the question and the field have separate roles. The final tests scroll to lower Continue and deal actions before checking those controls. The case with a waiting three-card batch verifies that **Make today's Reel** stays visible and the same batch reopens.

The first full run passed 41 of 42 cases. The Home insights test needed a scroll to its last comparison label. The corrected case passed on its own before the final tagged run used the same app build.

## Media and scope

The two 402 × 874 Home screenshots use the same unfinished Reel with the keyboard closed and open. They are in `~/.codex-runs/mira-t23c-20261130/shots/`. The draft pull request includes a short recording from the passing focused Home case.

This round covers the light appearance at the standard text size. VoiceOver speech, the dark appearance, and the physical phone remain outside this proof. The phone round is pending.
