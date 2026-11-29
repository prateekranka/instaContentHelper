#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root="$PWD"
bin="$HOME/.codex/bin"
udid=00008140-000611E83AD3001C
team=4JRB53LG5C
bundle=com.prateekranka.creatorcontenthelper
dry=0
keep_only=0
fail() { printf '%s\n' "$1" >&2; exit 1; }
while (($#)); do
  case "$1" in
    --app)
      (($# >= 2)) && [[ -n "$2" ]] || fail 'Set --app to the signed Debug iPhone app.'
      shift 2 ;;
    --keep-before-only) keep_only=1; shift ;;
    --dry-run) dry=1; shift ;;
    --help) echo 'Usage: scripts/mira-phone-smoke.sh [--keep-before-only | --app APP] [--dry-run]'; exit 0 ;;
    *) fail "Unknown option $1." ;;
  esac
done

if ((dry)); then
  if ((keep_only)); then
    printf 'Prepare the signed XCTest runner and check the installed app.\n'
    printf 'Confirm AI permission is Allowed and Instagram is connected.\n'
  else
    printf 'Full smoke is blocked. Today saves a Reel on dispatch and can exceed six text requests.\n'
  fi
  exit 0
fi

((keep_only)) || fail 'Full smoke is blocked. Today saves a Reel on dispatch and can exceed six text requests.'

env_file="$root/work/keep/pr37-phone-3.env"
[[ -r "$env_file" ]] || fail 'Copy the phone environment to work/keep/pr37-phone-3.env.'
set -a
source "$env_file" >/dev/null 2>&1
set +a
[[ "${AGENT_DEVICE_IOS_TEAM_ID:-}" == "$team" ]] || fail 'Set the XCTest runner team to 4JRB53LG5C.'
unset AGENT_DEVICE_DAEMON_BASE_URL AGENT_DEVICE_DAEMON_AUTH_TOKEN
unset MIRA_E2E_D2_ENDPOINT MIRA_D2_FIXTURE_CONTROL MIRA_E2E_CONSENT_FIXTURE MIRA_E2E_FIXTURE_SESSION

export MIRA_E2E_PHONE_RUN_DIR="$("$bin/evidence-path.sh" --root "$root/work/evidence" --label mira-phone-smoke)"
run="$MIRA_E2E_PHONE_RUN_DIR"
export AGENT_DEVICE_STATE_DIR="$run/agent-device" AGENT_DEVICE_IOS_RUNNER_DERIVED_PATH="$run/runner-derived"
export AGENT_DEVICE_IOS_RUNNER_LEASE_DIR="$run/runner-leases"
export MIRA_E2E_DEVICE="Bobby’s" MIRA_E2E_BUNDLE="$bundle" MIRA_E2E_INSTALL=0
export MIRA_E2E_DRIVER_SESSION="mira-t2-phone-$$"
export MIRA_E2E_LIVE_LEDGER_DIR="$run/live-ledger" MIRA_E2E_LIVE_REQUEST_LIMIT=6 MIRA_E2E_LIVE_PICTURE_LIMIT=15
mkdir -p "$MIRA_E2E_LIVE_LEDGER_DIR" "$HOME/.config/sim-guard/leases"
lock="$HOME/.config/sim-guard/leases/$udid"
mkdir "$lock" 2>/dev/null || fail 'Another test is using the iPhone.'
printf 'Evidence: %s\n' "$run"
started=$SECONDS
printf 'step\tstart_ist\tend_ist\tseconds\texit\n' >"$run/times.tsv"
started_ist="$(TZ=Asia/Kolkata date '+%F %T')"

cleanup() {
  local result=$?
  trap - EXIT INT TERM
  set +e
  if [[ -d "$AGENT_DEVICE_STATE_DIR" ]]; then
    node_modules/.bin/agent-device daemon stop --clean --state-dir "$AGENT_DEVICE_STATE_DIR" \
      >"$run/cleanup.log" 2>&1 || { echo 'Could not release the XCTest runner.' >&2; result=1; }
  fi
  rmdir "$lock" || result=1
  if [[ ! -f "$MIRA_E2E_LIVE_LEDGER_DIR/live-requests.jsonl" ]]; then
    : >"$MIRA_E2E_LIVE_LEDGER_DIR/live-requests.jsonl"
  fi
  jq -s '{
    textRequestsReserved: (map(.calls // 0) | add // 0),
    pictureSlotsReserved: (map(.pictureSlots // 0) | add // 0),
    picturesObserved: (map(.pictures // 0) | add // 0)
  }' "$MIRA_E2E_LIVE_LEDGER_DIR/live-requests.jsonl" >"$run/live-counts.json" || result=1
  printf 'total\t%s\t%s\t%s\t%s\n' "$started_ist" "$(TZ=Asia/Kolkata date '+%F %T')" \
    "$((SECONDS - started))" "$result" >>"$run/times.tsv"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

step() {
  local name="$1" start=$SECONDS result=0 start_ist
  shift
  start_ist="$(TZ=Asia/Kolkata date '+%F %T')"
  "$@" || result=$?
  printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$start_ist" "$(TZ=Asia/Kolkata date '+%F %T')" \
    "$((SECONDS - start))" "$result" >>"$run/times.tsv"
  if ((result)); then
    if [[ "$name" != setup ]]; then echo "Phone smoke stopped at $name. See $run." >&2; fi
    exit "$result"
  fi
  printf '%s passed in %s seconds.\n' "$name" "$((SECONDS - start))"
}

scenario() {
  local folder="$run/$1" title="$2"
  mkdir -p "$folder"
  local selects=(--config e2e.mira-live-journey.config.ts --tag @phone-smoke --grep "$title")
  npx --no-install e2e list "${selects[@]}" --reporter json >"$folder/selection.json" 2>"$folder/selection.stderr.log" \
    && jq -e '.pairs | length == 1' "$folder/selection.json" >/dev/null || return 1
  "$bin/command-watchdog.sh" --timeout-seconds 900 --stdout "$folder/e2e.stdout.log" --stderr "$folder/e2e.stderr.log" -- \
    npx --no-install e2e run "${selects[@]}" --output "$folder" --reporter list,markdown --video=off \
    --trace=retain-on-failure \
    && jq -e '.run.summary | .selected == 1 and .passed == 1' "$folder/report.json" >/dev/null
}

keep='^Smoke Keep preserves AI permission and the connected Instagram account$'
step setup scripts/mira-phone-setup.sh --reuse-runner
jq -e --arg udid "$udid" --arg name "$MIRA_E2E_DEVICE" \
  '.success and .data.deviceId == $udid and .data.deviceName == $name' "$run/runner.json" >/dev/null \
  || fail 'The prepared runner does not match Bobby’s iPhone.'
step keep-before scenario keep-before "$keep"
