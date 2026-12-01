#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"

run_sim=0
sims=1
skip_api=0
dry_run=0
base_ref="origin/main"
derived_path="${MIRA_FAST_DERIVED_DATA:-$root/work/DerivedData}"

while (($#)); do
  case "$1" in
    --sim) run_sim=1; shift ;;
    --sims)
      (($# >= 2)) || { echo "Missing value for --sims." >&2; exit 2; }
      sims="$2"; shift 2 ;;
    --no-api) skip_api=1; shift ;;
    --dry-run) dry_run=1; shift ;;
    --base)
      (($# >= 2)) || { echo "Missing value for --base." >&2; exit 2; }
      base_ref="$2"; shift 2 ;;
    --help|-h)
      cat <<'EOF'
Usage: scripts/check-before-push.sh [options]

Runs only the fast checks needed for your changed files before pushing to main.

Options:
  --sim           Also build incrementally once and run targeted simulator tests.
  --sims 1|2      Number of simulators to use with --sim (default: 1).
  --no-api        Skip npx e2e run --config e2e.mira-api.config.ts.
  --base REF      Diff base ref (default: origin/main).
  --dry-run       Print what would run without executing commands.
EOF
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

plan_json="$(python3 "$root/scripts/mira-test-areas.py" --json --base "$base_ref")"

read_field() {
  python3 -c 'import json, sys; d = json.loads(sys.argv[1]); v = d[sys.argv[2]]; print("1" if v is True else "0" if v is False else ",".join(v) if isinstance(v, list) else str(v))' "$plan_json" "$1"
}

files_csv="$(read_field files)"
needs_state_doc="$(read_field needs_state_doc)"
needs_agent_rules="$(read_field needs_agent_rules)"
needs_swift_core="$(read_field needs_swift_core)"
needs_backend_check="$(read_field needs_backend_check)"
needs_api_e2e="$(read_field needs_api_e2e)"
needs_sql_check="$(read_field needs_sql_check)"
sim_mode="$(read_field simulator_mode)"
sim_tags="$(read_field simulator_tags)"
needs_phone="$(read_field needs_phone)"
phone_reasons="$(read_field phone_reasons)"

if [[ -z "$files_csv" ]]; then
  echo "No changed files compared to $base_ref."
  exit 0
fi

echo "=== Mira pre-push check (base: $base_ref) ==="
skipped=()
ran=0
run_step() {
  local label="$1"
  shift
  echo "-> $label"
  if ((dry_run)); then
    printf '   [dry-run]'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
  ran=$((ran + 1))
}

if [[ "$needs_state_doc" == "1" ]]; then
  run_step "State machine tables" python3 scripts/check-state-machine-doc.py
fi

if [[ "$needs_agent_rules" == "1" ]]; then
  run_step "Agent rules" python3 scripts/check-agent-rules.py
fi

if [[ "$needs_swift_core" == "1" ]]; then
  if command -v swift >/dev/null 2>&1 || [[ -x "$root/work/swift/usr/bin/swift" ]]; then
    run_step "MiraCore Swift build" bash scripts/mira-core-check.sh
  else
    echo "-> Skipping MiraCore Swift build (swift binary not found locally)."
    skipped+=("MiraCore Swift build")
  fi
fi

if [[ "$needs_backend_check" == "1" ]]; then
  if command -v deno >/dev/null 2>&1; then
    run_step "Deno backend type-check" deno task ci:backend
  else
    echo "-> WARNING: deno not installed; backend type-check skipped." >&2
    skipped+=("Deno backend type-check")
  fi
fi

if [[ "$needs_sql_check" == "1" ]]; then
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    run_step "PostgreSQL migration check" python3 scripts/mira-sql-check.py
  else
    echo "-> NOTE: Mira SQL migrations changed, but Docker is not running. Run 'python3 scripts/mira-sql-check.py' or rely on CI."
    skipped+=("PostgreSQL migration check")
  fi
fi

if [[ "$needs_api_e2e" == "1" && "$skip_api" == "0" ]]; then
  if [[ -x "$root/node_modules/.bin/e2e" ]]; then
    run_step "Mira API E2E scenarios" npx --no-install e2e run --config e2e.mira-api.config.ts
  else
    echo "-> NOTE: Run 'npm ci' then 'npx e2e run --config e2e.mira-api.config.ts' for API E2E checks."
    skipped+=("Mira API E2E scenarios")
  fi
fi

echo ""
echo "=== Tier 2: Simulator ==="
if [[ "$sim_mode" == "skip" ]]; then
  echo "Simulator: SKIP (no iOS files changed)."
else
  sim_args=(--sims "$sims")
  if [[ "$sim_mode" == "tags" && -n "$sim_tags" ]]; then
    sim_args+=(--tag "$sim_tags")
  fi
  if ((run_sim)); then
    if [[ "$(uname -s)" != "Darwin" ]]; then
      echo "Simulator run requires macOS with Xcode." >&2
      exit 1
    fi
    app_path="$derived_path/Build/Products/Debug-iphonesimulator/ContentHelper.app"
    run_step "Incremental Simulator build" xcodebuild \
      -project "$root/CreatorContentOS.xcodeproj" \
      -scheme CreatorContentOS \
      -configuration Debug \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$derived_path" \
      CODE_SIGNING_ALLOWED=NO \
      ONLY_ACTIVE_ARCH=YES \
      COMPILER_INDEX_STORE_ENABLE=NO \
      build
    run_step "Targeted Simulator E2E" scripts/mira-sim-pair.sh "${sim_args[@]}" --app "$app_path"
  else
    if [[ "$sim_mode" == "tags" ]]; then
      echo "Recommended targeted simulator run (at end of feature):"
      echo "  scripts/check-before-push.sh --sim"
      echo "  (tags: $sim_tags)"
    else
      echo "Full simulator run recommended before TestFlight (shared/project file changed):"
      echo "  scripts/check-before-push.sh --sim --sims 2"
    fi
  fi
fi

echo ""
echo "=== Tier 3: Physical iPhone ==="
if [[ "$needs_phone" == "1" ]]; then
  echo "Phone check: NEEDED before TestFlight."
  echo "  Touched hardware/OS boundary: $phone_reasons"
  echo "  Fastest check: run 'scripts/mira-phone-smoke.sh --keep-before-only' + a 5-min manual Reel pass on device."
else
  echo "Phone check: SKIP (no camera, mic, Photos, OAuth, or Share Extension files changed)."
fi

echo ""
if ((dry_run)); then
  echo "DRY RUN: no checks ran."
elif ((${#skipped[@]})); then
  echo "INCOMPLETE: the Tier 1 checks that ran passed. Not checked:"
  printf '  - %s\n' "${skipped[@]}"
  exit 3
elif ((ran == 0)); then
  echo "PASS: no Tier 1 checks needed for these files."
else
  echo "PASS: Tier 1 checks complete."
fi
