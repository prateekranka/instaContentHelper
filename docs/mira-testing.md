# Mira test rounds

Use TesterArmy e2e. For each PR, run the changed areas and core scenarios on two simulators. Then run the phone smoke check. Allow about 40 minutes for the round. Plan about 6 minutes for core on two warm simulators and about 15 minutes for phone smoke. Builds, runner startup, live AI and the number of changed areas affect the time. Use the full simulator list before TestFlight or on request.

## Simulator round

Install the locked Node dependencies with `npm ci`. Fetch `origin/main` before choosing the areas.

```sh
selection=$(scripts/mira-test-areas.py) && if [ -n "$selection" ]; then
  scripts/mira-sim-pair.sh --tag "${selection#--tag }"
else
  scripts/mira-sim-pair.sh
fi
```

The selector uses `git diff --name-only origin/main...HEAD`. It prints its reason to stderr. A change limited to docs or evidence selects core. A shared or unknown file selects the full simulator list. The full selection leaves the argument list empty.

```sh
scripts/mira-sim-pair.sh --tag @core,@words
scripts/mira-sim-pair.sh --tag @home --exclude-tag @d2 --grep 'E1'
scripts/mira-sim-pair.sh --sims 1 --tag @core
scripts/mira-sim-pair.sh --app work/DerivedData/Build/Products/Debug-iphonesimulator/ContentHelper.app
scripts/mira-test-areas.py --dry-run
scripts/mira-sim-pair.sh --dry-run --tag @core
```

The pair script builds one app unless you supply its path. It assigns shard 1 to Sim Guard iPhone 1 and shard 2 to iPhone 2. Single mode defaults to iPhone 2. Use `--sims 1 --iphone 1` to select iPhone 1. Each shard gets its own runner, fixture, HTTPS port, CA and evidence. The simulator app uses sample data and the loopback D2 fixture.

For a shard with `@clips-fixture`, the script enables Photos and Speech through Sim Guard. It adds four dated videos made with FFmpeg and the macOS Samantha voice.

Each shard continues after a scenario fails. The pair waits for both and writes `summary.md` and `summary.json` under the printed evidence path. Reports include scenario results, error codes and times. A failed build, install, fixture or test gives a nonzero exit. A busy simulator or held lease stops the run. Cleanup stops owned runners and fixtures and releases the simulators. It preserves existing simulator apps and keychain entries. The fixture CA expires after two days.

## Tags

| Tags | Area |
| --- | --- |
| `@home`, `@words`, `@shots` | Home, script, shot list and filming |
| `@brand`, `@deals`, `@reel` | My Brand, deal briefs, saved Reels and delivery |
| `@insights`, `@consent`, `@d2` | Instagram insights, AI permission, wait steps and shot pictures |
| `@clips` | Add your clips and the Photos clip finder |
| `@edit` | Reel versions, Ask Mira edits, Undo and the share handoff |
| `@clips-fixture` | Photos and Speech setup for clip-finder cases |
| `@core` | Simulator checks for the main paths |
| `@phone-smoke` | Scenarios used in the short phone round |
| `@phone-only` | Real keyboard, account state, live AI, Photos, Join Reel or share targets |

The simulator script always excludes `@phone-only`. The API and older live suites have separate configs. Run those suites when their scope and prerequisites apply.

Core checks:

1. The Home bottom box makes today's Reel while a Reel is in progress. Continue opens the saved Reel.
2. Home shows Continue and the Words action for each unfinished Reel.
3. The Home, Deals and My Brand bottom boxes show their own prompts. My Brand can open an archived sample Reel.
4. A sample Reel restores Words, the one-page shot list and the saved shot.
5. The D2 wait screen follows server steps and opens the first ready card.
6. The Projects shot list asks for word approval before filming.
7. Sample Instagram insights offer Connect again after permission is missing.
8. The clip finder matches videos from Photos and starts the edit.
9. The edit fixture renders three versions from bundled clips. It checks decoded openings, playback and actual movie lengths. It accepts Faster with speech denied, reopens the changed version, undoes it, and selects a different movie. After another relaunch, it checks the saved file and Instagram share action.

```sh
npx e2e list --tag @core
npx e2e list --config e2e.mira-live-journey.config.ts --tag @phone-smoke
```

## Phone smoke

Use the installed Mira app for the first Keep check. Put the private signing environment in `work/keep/pr37-phone-3.env`.

```sh
scripts/mira-phone-setup.sh --dry-run
scripts/mira-phone-smoke.sh --keep-before-only --dry-run
scripts/mira-phone-smoke.sh --keep-before-only
```

Keep checks that AI permission is Allowed and the connected Instagram account has a follower count. Setup and the Keep check share one signed XCTest runner. The script releases the runner and records its times and live AI ledger in the printed evidence directory.

The full smoke stops at preflight. Make today’s Reel saves a new Today Reel before card selection. Three card jobs can make up to nine text requests with server retries. The round permits six text requests, fifteen pictures and zero new Reels.

When the live path meets those limits, the full sequence is Keep, install over Mira, Keep again, live Today cards, Home keyboard, share sheet cancellation, and final Keep. Prove the worst-case live budget before dispatch and record it in the live ledger. Stop after the three cards become ready and capture the screen before selecting an idea. Take separate Home screenshots with the keyboard open and after Done closes it.

## Source checks

```sh
python3 scripts/check-agent-rules.py
python3 scripts/prove-agent-rules.py
```
