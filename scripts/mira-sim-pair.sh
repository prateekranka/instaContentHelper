#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root="$PWD"
guard="$HOME/.codex/skills/sim-guard/sim-guard.sh"
bin="$HOME/.codex/bin"
pool="$HOME/.config/sim-guard/pool"
lease_root="$HOME/.config/sim-guard/leases"
one=55806CE9-F67E-4C13-9A5E-CC33F6661EFE
two=9B8EA2C0-C0EC-413F-BA28-81E584D6E09C
sims=2
iphone=
app=
dry=0
filters=()
while (($#)); do
  case "$1" in
    --sims|--iphone|--app|--tag|--exclude-tag|--grep)
      if (($# < 2)) || [[ -z "$2" ]]; then echo "Missing value for $1." >&2; exit 2; fi
      case "$1" in
        --sims) sims="$2" ;;
        --iphone) iphone="$2" ;;
        --app) app="$2" ;;
        *) filters+=("$1" "$2") ;;
      esac
      shift 2 ;;
    --dry-run) dry=1; shift ;;
    --help) echo 'Usage: scripts/mira-sim-pair.sh [--sims 1|2] [--iphone 1|2] [--app APP] [--tag TAGS] [--exclude-tag TAGS] [--grep REGEX] [--dry-run]'; exit 0 ;;
    *) echo "Unknown option $1." >&2; exit 2 ;;
  esac
done
case "$sims" in
  1)
    case "${iphone:-2}" in
      1) devices=("$one"); slots=(1) ;;
      2) devices=("$two"); slots=(2) ;;
      *) echo 'Use --iphone 1 or --iphone 2.' >&2; exit 2 ;;
    esac ;;
  2)
    [[ -z "$iphone" ]] || { echo 'Use --iphone with --sims 1.' >&2; exit 2; }
    devices=("$one" "$two"); slots=(1 2) ;;
  *) echo 'Use --sims 1 or --sims 2.' >&2; exit 2 ;;
esac
fail() { printf '%s\n' "$1" >&2; exit 1; }
fixture_session="mira-t2-$(date -u +%Y%m%dT%H%M%S)-$$"
export MIRA_E2E_FIXTURE_SESSION="$fixture_session"
e2e=(npx --no-install e2e)
selection=(--config e2e.mira.config.ts ${filters[@]+"${filters[@]}"} --exclude-tag @phone-only)
if ((dry)); then
  printf 'App: %s\n' "${app:-Build one Debug simulator app.}"
  printf 'Selection:'; printf ' %q' "${selection[@]}"; printf '\n'
  for index in "${!devices[@]}"; do
    printf 'iPhone %s (%s)' "${slots[index]}" "${devices[index]}"
    if ((sims == 2)); then printf ' --shard %s/2' "$((index + 1))"; fi
    printf ' with its own runner, fixture port, CA and report.\n'
  done
  echo 'Wait for the reports, write summary.md and summary.json, and release resources.'
  exit 0
fi
[[ -x node_modules/.bin/e2e ]] || fail 'Install the locked Node dependencies with npm ci.'
locked_runner="$(jq -er '.packages["node_modules/agent-device"].version' package-lock.json)"
cli_runner="$(node_modules/.bin/agent-device --version)" \
  || fail 'Could not read the agent-device CLI version. Run npm ci.'
engine_runner="$(npm ls agent-device --json | jq -er '.dependencies["@e2e-dev/mobile"].dependencies["agent-device"].version')" \
  || fail 'Could not verify the agent-device version used by TesterArmy. Run npm ci.'
[[ "$cli_runner" == "$locked_runner" && "$engine_runner" == "$locked_runner" ]] \
  || fail "The lockfile requires agent-device $locked_runner. The CLI uses $cli_runner and TesterArmy uses $engine_runner. Run npm ci."
run="$("$bin/evidence-path.sh" --root "$root/work/evidence" --label mira-sim-pair)"
printf 'Evidence: %s\n' "$run"
started=$SECONDS
locks=()
leased=()
keyboard_restores=()
workers=()
fixtures=()

keyboard_preference() {
  local udid="$1" operation="$2"
  shift 2
  xcrun simctl spawn "$udid" defaults "$operation" \
    com.apple.keyboard.preferences AutomaticMinimizationEnabled "$@"
}

cleanup() {
  local result=$? cleanup_result=0 index slot udid
  set +e
  trap - EXIT INT TERM
  for index in "${!workers[@]}"; do
    kill -TERM "${workers[index]}" 2>/dev/null
    wait "${workers[index]}" 2>/dev/null
  done
  for slot in "${slots[@]}"; do
    if [[ -d "$run/iphone-$slot/agent-device" ]]; then
      node_modules/.bin/agent-device daemon stop --clean --state-dir "$run/iphone-$slot/agent-device" \
        >>"$run/cleanup.log" 2>&1 || cleanup_result=1
    fi
  done
  for index in "${!fixtures[@]}"; do
    kill "${fixtures[index]}" 2>/dev/null
    wait "${fixtures[index]}" 2>/dev/null
  done
  for udid in ${keyboard_restores[@]+"${keyboard_restores[@]}"}; do
    if keyboard_preference "$udid" write -bool true && [[ "$(keyboard_preference "$udid" read)" == 1 ]]; then
      printf '%s: restored keyboard automatic minimization.\n' "$udid"
    else
      printf '%s: could not restore keyboard automatic minimization.\n' "$udid"
      cleanup_result=1
    fi
  done >>"$run/cleanup.log" 2>&1
  for index in "${!leased[@]}"; do
    "$guard" release "${leased[index]}" --keep-apps >>"$run/cleanup.log" 2>&1 || cleanup_result=1
  done
  for index in "${!locks[@]}"; do
    rmdir "${locks[index]}" || cleanup_result=1
  done
  for slot in "${slots[@]}"; do
    rm -f "$run/iphone-$slot/tls/"{ca.key,ca.srl,server.key,server.csr}
  done
  if ((cleanup_result)); then
    echo "Simulator cleanup failed. See $run/cleanup.log." >&2
    if ((result == 0)); then result=1; fi
  fi
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$lease_root"
"$guard" preflight >"$run/sim-guard.log" 2>&1 || fail "Sim Guard preflight failed. See $run/sim-guard.log."
for index in "${!devices[@]}"; do
  udid="${devices[index]}"
  slot="${slots[index]}"
  awk -v udid="$udid" '$1 == udid { found=1 } END { exit !found }' "$pool" || fail "iPhone $slot is missing from the Sim Guard pool."
  mkdir "$lease_root/$udid" || fail "Another test has the iPhone $slot lease."
  locks+=("$lease_root/$udid")
  printf '%s\n' "$udid" >"$run/pool-$slot"
  xcrun simctl list devices --json | jq -e --arg id "$udid" \
    'any(.devices[][]; .udid == $id and .state == "Shutdown" and .isAvailable)' >/dev/null \
    || fail "Sim Guard iPhone $slot is busy or unavailable."
done

unset AGENT_DEVICE_DAEMON_BASE_URL AGENT_DEVICE_DAEMON_AUTH_TOKEN
unset AGENT_DEVICE_IOS_PROVISIONING_PROFILE AGENT_DEVICE_IOS_SIGNING_IDENTITY AGENT_DEVICE_IOS_TEAM_ID
unset MIRA_E2E_INSTALL MIRA_E2E_CONSENT_FIXTURE MIRA_E2E_D2_ENDPOINT MIRA_D2_FIXTURE_CONTROL
"${e2e[@]}" list "${selection[@]}" --reporter json >"$run/selection.json" 2>"$run/selection.err" \
  || fail "Test selection failed. See $run/selection.err."
jq -er '.pairs[] | "\(.file) › \(.title) [\(.target)] \(.tags | map("#" + .) | join(" "))"' \
  "$run/selection.json" >"$run/selection.txt" || fail "No tests were collected."
unset MIRA_E2E_CLIPS_DATE
clip_slots=()
if rg -q ' #@clips-fixture([[:space:]]|$)' "$run/selection.txt"; then
  bash scripts/mira-clip-fixtures.sh "$run/clips" >"$run/clips.log" 2>&1 \
    || fail "Could not generate the Photos videos. See $run/clips.log."
  MIRA_E2E_CLIPS_DATE="$(cat "$run/clips/date.txt")"
  export MIRA_E2E_CLIPS_DATE
  for index in "${!devices[@]}"; do
    if ((sims == 2)); then
      shard_selection="$run/selection-${slots[index]}.txt"
      "${e2e[@]}" list "${selection[@]}" --shard "$((index + 1))/2" --pass-with-no-tests >"$shard_selection" 2>&1 \
        || fail "Shard selection failed. See $shard_selection."
      if ! rg -q ' #@clips-fixture([[:space:]]|$)' "$shard_selection"; then continue; fi
    fi
    clip_slots[index]=1
  done
fi
for index in "${!devices[@]}"; do
  udid="${devices[index]}"
  slot="${slots[index]}"
  sim_profile=",${SIMSLIM_EXCEPT:-store,web},"
  if [[ "${clip_slots[index]:-}" == 1 ]]; then
    for category in photos siri; do
      if [[ "$sim_profile" != *",$category,"* ]]; then sim_profile+="$category,"; fi
    done
  fi
  sim_profile="${sim_profile#,}"
  SIM_GUARD_CONFIG="$run/pool-$slot" SIMSLIM_EXCEPT="${sim_profile%,}" "$guard" acquire >>"$run/sim-guard.log" 2>&1 \
    || fail "Could not acquire Sim Guard iPhone $slot. See $run/sim-guard.log."
  leased+=("$udid")
  "$bin/simulator-preflight.sh" --udid "$udid" >>"$run/sim-guard.log" 2>&1 \
    || fail "Simulator preflight failed for iPhone $slot. See $run/sim-guard.log."
  if [[ "${clip_slots[index]:-}" == 1 ]]; then
    simslim doctor "$udid" --requires photos,siri >>"$run/sim-guard.log" 2>&1 \
      || fail "Photos or Speech is disabled on iPhone $slot. See $run/sim-guard.log."
  fi
  if minimization="$(keyboard_preference "$udid" read 2>&1)"; then
    [[ "$minimization" == 0 || "$minimization" == 1 ]] || fail "Unexpected keyboard preference on iPhone $slot."
    if [[ "$minimization" == 1 ]]; then
      keyboard_restores+=("$udid")
      keyboard_preference "$udid" write -bool false >>"$run/sim-guard.log" 2>&1 \
        || fail "Could not disable keyboard automatic minimization on iPhone $slot. See $run/sim-guard.log."
      [[ "$(keyboard_preference "$udid" read)" == 0 ]] || fail "Keyboard preference did not apply on iPhone $slot."
    fi
    printf 'iPhone %s keyboard automatic minimization: %s -> 0\n' "$slot" "$minimization" >>"$run/sim-guard.log"
  elif [[ "$minimization" == *"Could not find key 'AutomaticMinimizationEnabled'"* ]]; then
    printf 'iPhone %s keyboard automatic minimization: unset\n' "$slot" >>"$run/sim-guard.log"
  else
    printf '%s\n' "$minimization" >>"$run/sim-guard.log"
    fail "Could not read the keyboard preference on iPhone $slot. See $run/sim-guard.log."
  fi
done
if [[ -z "$app" ]]; then
  derived="$run/DerivedData"
  "$bin/xcode-proof-preflight.sh" --source-root "$root" --evidence-dir "$run" \
    --udid "${devices[0]}" --derived-data-path "$derived" >"$run/build-preflight.log" 2>&1 \
    || fail "Xcode preflight failed. See $run/build-preflight.log."
  "$bin/disk-preflight.sh" >>"$run/build-preflight.log" 2>&1 \
    || fail "Disk preflight failed. See $run/build-preflight.log."
  result_bundle="$run/Build.xcresult"
  "$bin/command-watchdog.sh" --timeout-seconds 1200 --stdout "$run/build.stdout.log" --stderr "$run/build.stderr.log" -- \
    xcodebuild -quiet -project CreatorContentOS.xcodeproj -scheme CreatorContentOS \
      -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
      -resultBundlePath "$result_bundle" CODE_SIGNING_ALLOWED=NO \
      'PRODUCT_BUNDLE_IDENTIFIER=$(MIRA_VERIFY_ID_$(TARGET_NAME))' \
      MIRA_VERIFY_ID_CreatorContentOS=com.prateekranka.creatorcontenthelper.codexverify \
      MIRA_VERIFY_ID_MiraShareExtension=com.prateekranka.creatorcontenthelper.codexverify.MiraShare build \
    || fail "The simulator build failed. See $run/build.stderr.log."
  app="$derived/Build/Products/Debug-iphonesimulator/ContentHelper.app"
elif [[ "$app" != /* ]]; then
  app="$root/$app"
fi
bundle="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
[[ -n "$bundle" ]] || fail 'The simulator app has no bundle identifier.'
export MIRA_E2E_APP="$app" MIRA_E2E_BUNDLE="$bundle" MIRA_E2E_INSTALL=0

start_fixture() {
  local slot="$1" udid="$2" dir="$run/iphone-$1" tls="$run/iphone-$1/tls" port
  mkdir -p "$tls"
  {
    openssl req -new -newkey rsa:2048 -nodes -x509 -sha256 -days 2 -subj "/CN=Mira $fixture_session iPhone $slot CA" \
      -keyout "$tls/ca.key" -out "$tls/ca.pem" -config <(printf '%s\n' '[req]' 'distinguished_name=dn' \
      'x509_extensions=ca' '[dn]' '[ca]' 'basicConstraints=critical,CA:TRUE' 'keyUsage=critical,keyCertSign,cRLSign' \
      'subjectKeyIdentifier=hash')
    openssl req -new -newkey rsa:2048 -nodes -subj '/CN=localhost' -keyout "$tls/server.key" -out "$tls/server.csr"
    openssl x509 -req -sha256 -days 2 -in "$tls/server.csr" -CA "$tls/ca.pem" -CAkey "$tls/ca.key" \
      -CAcreateserial -out "$tls/server.pem" -extfile <(printf '%s\n' 'basicConstraints=critical,CA:FALSE' \
      'keyUsage=critical,digitalSignature,keyEncipherment' 'extendedKeyUsage=serverAuth' 'subjectAltName=DNS:localhost,IP:127.0.0.1')
    xcrun simctl keychain "$udid" add-root-cert "$tls/ca.pem"
  } >"$dir/tls.log" 2>&1
  : >"$dir/fixture.log"
  MIRA_D2_FIXTURE_TLS_DIR="$tls" MIRA_D2_FIXTURE_PORT=0 node tests/fixtures/mira-d2-server.mjs >"$dir/fixture.log" 2>&1 &
  fixtures+=("$!")
  for ((check=0; check<50; check++)); do
    port="$(head -n 1 "$dir/fixture.log")"
    if [[ "$port" =~ ^[0-9]+$ ]]; then
      curl --noproxy '*' --cacert "$tls/ca.pem" -fsS --max-time 2 "https://127.0.0.1:$port/health" >"$dir/health.json" \
        && printf '%s\n' "$port" >"$dir/port" && return
    fi
    kill -0 "${fixtures[${#fixtures[@]}-1]}" 2>/dev/null || break
    sleep 0.1
  done
  fail "The D2 fixture did not start for iPhone $slot. See $dir/fixture.log."
}

for index in "${!devices[@]}"; do
  udid="${devices[index]}"
  slot="${slots[index]}"
  mkdir -p "$run/iphone-$slot"
  xcrun simctl install "$udid" "$app" >"$run/iphone-$slot/install.log" 2>&1 \
    || fail "The app install failed on iPhone $slot. See $run/iphone-$slot/install.log."
  if [[ "${clip_slots[index]:-}" == 1 ]]; then
    xcrun simctl addmedia "$udid" "$run/clips/"*.mov >"$run/iphone-$slot/clips.log" 2>&1 \
      || fail "Could not add the videos to Photos on iPhone $slot. See $run/iphone-$slot/clips.log."
  fi
  start_fixture "$slot" "$udid"
done
for index in "${!devices[@]}"; do
  slot="${slots[index]}"
  dir="$run/iphone-$slot"
  shard=()
  if ((sims == 2)); then shard=(--shard "$((index + 1))/2" --pass-with-no-tests); fi
  endpoint="https://127.0.0.1:$(cat "$dir/port")"
  AGENT_DEVICE_STATE_DIR="$dir/agent-device" AGENT_DEVICE_IOS_RUNNER_DERIVED_PATH="$dir/runner-derived" \
  AGENT_DEVICE_IOS_RUNNER_LEASE_DIR="$dir/runner-leases" MIRA_E2E_OUTPUT="$dir" MIRA_E2E_FIXTURE_SESSION="$fixture_session-$slot" \
  MIRA_E2E_DRIVER_SESSION="$fixture_session-$slot" MIRA_E2E_DEVICE="${devices[index]}" \
  MIRA_E2E_D2_ENDPOINT="$endpoint" MIRA_D2_FIXTURE_CONTROL="$endpoint" NODE_EXTRA_CA_CERTS="$dir/tls/ca.pem" \
  "$bin/command-watchdog.sh" --timeout-seconds 2400 --stdout "$dir/e2e.stdout.log" --stderr "$dir/e2e.stderr.log" -- \
    "${e2e[@]}" run "${selection[@]}" ${shard[@]+"${shard[@]}"} \
    --output "$dir" --trace=retain-on-failure --video=off --reporter list,markdown &
  workers+=("$!")
done

for index in "${!workers[@]}"; do
  code=0
  wait "${workers[index]}" || code=$?
  printf '%s\n' "$code" >"$run/iphone-${slots[index]}/exit"
done
workers=()
python3 - "$run" "$((SECONDS - started))" "${slots[@]}" <<'PY'
from collections import Counter
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
summary = {"wallSeconds": int(sys.argv[2]), "shards": [], "scenarios": []}
lines = ["# Mira simulator results", "", f"Wall time: {summary['wallSeconds']} s.", "",
         "| iPhone | Scenario | Result | Error code | Seconds |", "| --- | --- | --- | --- | --- |"]
pairs = json.loads((root / "selection.json").read_text())["pairs"]
expected = Counter((pair["file"], tuple(pair["titlePath"])) for pair in pairs)
required = {(pair["file"], tuple(pair["titlePath"])) for pair in pairs
            if {"@camera", "@history", "@core"}.intersection(pair["tags"])}
observed = Counter()
failed = False
for slot in sys.argv[3:]:
    directory = root / f"iphone-{slot}"
    shard = {"iPhone": int(slot), "exitCode": int((directory / "exit").read_text()), "errors": []}
    summary["shards"].append(shard)
    try:
        document = json.loads((directory / "report.json").read_text())
        report = document.get("run", document)
        shard["errors"] = [error.get("code") for error in report.get("errors", [])]
        for result in report["results"]:
            if result.get("selected") is False:
                continue
            key = (result["file"], tuple(result["titlePath"]))
            observed[key] += 1
            attempts = result.get("attempts", [])
            error = result.get("error") or (attempts[-1].get("error") if attempts else None) or {}
            elapsed = result.get("durationMs") or sum(attempt.get("durationMs", 0) for attempt in attempts)
            row = {"iPhone": int(slot), "file": result["file"], "title": " › ".join(result["titlePath"]),
                   "result": result["status"], "errorCode": error.get("code"), "durationMs": elapsed}
            summary["scenarios"].append(row)
            title = row["title"].replace("|", r"\|")
            lines.append(f"| {slot} | {title} | {row['result']} | {row['errorCode'] or ''} | {elapsed / 1000:.1f} |")
            failed |= row["result"] in {"failed", "timed-out", "interrupted"}
            failed |= key in required and row["result"] != "passed"
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        shard["errors"].append("REPORT_UNAVAILABLE")
    failed |= bool(shard["exitCode"] or shard["errors"])
    if shard["exitCode"] or shard["errors"]:
        lines.append(f"| {slot} | Shard | failed | {', '.join(filter(None, shard['errors'])) or shard['exitCode']} | |")
for label, difference in [("Missing", expected - observed), ("Unexpected", observed - expected)]:
    for (filename, title), count in difference.items():
        failed = True
        lines.append(f"| — | {label} result ({count}) for {filename} › {' › '.join(title)} | failed | | |")
if not summary["scenarios"]:
    failed = True
    lines.extend(["", "No scenarios ran."])
summary["passed"] = not failed
(root / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
(root / "summary.md").write_text("\n".join(lines) + "\n")
print(root / "summary.md")
sys.exit(int(failed))
PY
