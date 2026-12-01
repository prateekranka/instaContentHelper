# Mira test rounds

Use TesterArmy e2e. These test time rules (owner, 1 Dec 2026) replace the older round plan. The full simulator list runs only before TestFlight or on request.

## Test time rules

1. Run only the tags for the screens and files that the change touches, plus the `Smoke Keep` scenario. Do not add `@core` to each round. `scripts/mira-test-areas.py` gives the touched tags.
2. Run the simulator tests one time per phase, at the end, on the final source. A reviewer runs only the tags for the files that it changed.
3. The phone check on real data is the main check. Use a short list for the changed screens and the Keep checks. Time box: 45 minutes. Never wait more than 20 minutes for the phone. Send the owner a notification when the phone needs a tap.
4. If a test fails because of the test or the tool, retry it one time. If it fails again, mark it skipped, record the reason and continue. Do not spend more than 15 minutes to repair one test.
5. GitHub builds the app with Xcode 27, the same major version as the owner's Mac. Changes merge straight into main. Check the GitHub build after each push to main and fix a failure at once.
6. The full simulator list runs only before TestFlight or on request.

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
8. The clip finder matches videos from Photos and starts the join. Completed export and playback require a physical iPhone.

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
