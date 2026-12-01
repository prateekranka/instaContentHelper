#!/usr/bin/env python3
import argparse
import json
from pathlib import Path
import subprocess
import sys

AREA_FILES = {
    "MiraHomeFeed.swift": ("home", "reel"),
    "MiraHomePickCard.swift": ("home", "reel"),
    "MiraHomeInsightsCards.swift": ("home", "insights"),
    "MiraHomeInsightsState.swift": ("home", "insights"),
    "MiraDailyNoteState.swift": ("home", "insights"),
    "MiraPickState.swift": ("home", "reel"),
    "MiraTodayCardState.swift": ("home", "d2"),
    "MiraVoiceInputState.swift": ("home", "words"),
    "MiraSpeechInput.swift": ("home", "words"),
    "MiraWordsState.swift": ("words", "shots"),
    "MiraScriptView.swift": ("words", "shots"),
    "MiraStoryboardView.swift": ("words", "shots", "reel"),
    "MiraReelProgress.swift": ("home", "words", "shots", "reel"),
    "MiraTaskStep.swift": ("home", "words", "shots", "reel"),
    "MiraProjectView.swift": ("words", "shots", "reel"),
    "MiraSupportingViews.swift": ("home", "words", "brand", "consent"),
    "MiraBriefState.swift": ("brand", "deals", "reel"),
    "MiraBrandDocumentState.swift": ("brand",),
    "MiraBrandInterview.swift": ("brand",),
    "MiraBrandView.swift": ("brand", "reel"),
    "MiraDeal.swift": ("deals", "home"),
    "MiraDealFixture.swift": ("deals",),
    "MiraDealBriefState.swift": ("deals",),
    "MiraDealCardState.swift": ("deals", "home"),
    "MiraDealTrackerState.swift": ("deals", "home"),
    "MiraDealsView.swift": ("deals", "home"),
    "MiraSharedBriefInbox.swift": ("deals",),
    "ShareViewController.swift": ("deals",),
    "MiraDelivery.swift": ("reel", "shots", "clips"),
    "MiraDeliveryFixture.swift": ("reel",),
    "MiraDeliveryBriefState.swift": ("reel", "deals"),
    "MiraTellBrandState.swift": ("reel", "deals"),
    "MiraReelJoinState.swift": ("reel",),
    "MiraReelPostState.swift": ("reel", "deals"),
    "MiraDeliveryView.swift": ("reel", "clips"),
    "MiraReelMedia.swift": ("reel", "clips", "camera"),
    "MiraClipFinder.swift": ("clips", "clips-fixture"),
    "MiraClipFinderFixture.swift": ("clips", "clips-fixture"),
    "MiraClipFinderMatching.swift": ("clips", "clips-fixture"),
    "MiraClipFinderPanel.swift": ("clips", "clips-fixture"),
    "MiraClipMatchState.swift": ("clips", "reel"),
    "MiraCameraCapture.swift": ("camera",),
    "MiraCameraCaptureFixture.swift": ("camera",),
    "MiraCameraCaptureFraming.swift": ("camera",),
    "MiraCameraCapturePipeline.swift": ("camera",),
    "MiraCameraCoach.swift": ("camera",),
    "MiraCameraView.swift": ("camera",),
    "MiraGhostReel.swift": ("ghost",),
    "MiraHistoryService.swift": ("history",),
    "MiraHistoryWatcher.swift": ("history",),
    "MiraHistoryViews.swift": ("history",),
    "MiraInsightsService.swift": ("insights", "home"),
    "MiraInsightsState.swift": ("insights", "home"),
    "MiraInsightsView.swift": ("insights", "home"),
    "InstagramInsights.swift": ("insights", "home"),
    "InstagramInsightsDTOs.swift": ("insights", "home"),
    "InstagramOAuth.swift": ("insights",),
    "MiraAIConsentState.swift": ("consent",),
    "AIConsentStore.swift": ("consent",),
    "AIConsentCopy.swift": ("consent",),
    "AppServices+AIConsent.swift": ("consent",),
    "AppServices.swift": ("consent",),
    "MiraProblemReports.swift": ("core",),
    "MiraE2Models.swift": ("home", "brand"),
    "MiraFixtures.swift": ("core",),
    "MiraValidation.swift": ("words", "shots", "reel"),
    "MiraAIRequest.swift": ("d2", "home", "words"),
    "MiraLibraryState.swift": ("core",),
    "MiraPersistence.swift": ("core",),
    "MiraLocation.swift": ("core", "tf1"),
    "MiraDesign.swift": ("core",),
    "MiraModels.swift": ("core",),
    "MiraStore.swift": ("core",),
    "MiraRootView.swift": ("core", "home"),
    "MiraGenerationService.swift": ("core", "d2"),
    "AppRuntime.swift": ("core", "consent"),
    "AppState.swift": ("core",),
    "CreatorContentOSApp.swift": ("core",),
    "DebugLaunchConfiguration.swift": ("core",),
    "AuthenticationDTOs.swift": ("core",),
    "AuthenticationService.swift": ("core",),
    "RuntimeConfigurationStore.swift": ("core",),
    "SupabaseClientFactory.swift": ("core",),
    "SupabaseDTOs.swift": ("core",),
    "SignInView.swift": ("core",),
    "AppRepositories.swift": ("core",),
    "PrivacyPolicyLinks.swift": ("core",),
    "mira-consent.e2e.ts": ("consent",),
    "mira-live.e2e.ts": ("home", "d2"),
    "mira-tf1.e2e.ts": ("tf1",),
    "mira-d2-server.mjs": ("d2", "home", "shots"),
    "mira-recorded-today.json": ("d2", "home", "shots"),
    "mira-camera-library.ts": ("camera",),
    "mira-e2-support.ts": ("home", "brand"),
}

PHONE_BOUNDARIES = {
    "MiraCameraCapture.swift": "real camera and Vision framing",
    "MiraCameraCaptureFraming.swift": "real camera and Vision framing",
    "MiraCameraCapturePipeline.swift": "real camera recording and audio",
    "MiraCameraCoach.swift": "real camera coaching and voice cues",
    "MiraCameraView.swift": "real camera UI",
    "MiraSpeechInput.swift": "real microphone and on-device speech",
    "MiraClipFinder.swift": "real Photos library and iCloud assets",
    "MiraClipFinderPanel.swift": "real Photos library picker",
    "MiraReelMedia.swift": "real AVFoundation HDR/video/voiceover export",
    "MiraDeliveryView.swift": "real Photos save, Instagram and WhatsApp handoff",
    "MiraHistoryWatcher.swift": "real CDN Reel download and speech extraction",
    "AuthenticationService.swift": "real Sign in with Apple and Keychain",
    "RuntimeConfigurationStore.swift": "real Keychain storage",
    "SignInView.swift": "real Sign in with Apple",
    "InstagramOAuth.swift": "real Instagram OAuth web session",
    "MiraInsightsView.swift": "real Instagram OAuth and disconnect",
    "MiraSharedBriefInbox.swift": "real App Group Share Extension handoff",
    "ShareViewController.swift": "real iOS Share Extension",
    "Info.plist": "iOS permissions and URL schemes",
    "CreatorContentOS.entitlements": "iOS entitlements and App Groups",
    "MiraShareExtension.entitlements": "Share Extension App Groups",
    "project.yml": "Xcode targets and build configuration",
    "project.pbxproj": "Xcode project configuration",
}

PHONE_BACKEND_DIRS = {
    "exchange-auth-session": "real Sign in with Apple session exchange",
    "ig-oauth-redirect": "real Instagram OAuth redirect",
    "instagram-connect": "real Instagram OAuth token exchange",
    "instagram-disconnect": "real Instagram disconnect",
    "instagram-insights": "real Instagram insights fetch",
}

FULL_SIM_FILES = {
    "project.yml",
    "project.pbxproj",
    "Info.plist",
    "e2e.mira.config.ts",
    "mobile-support.ts",
    "mira-journey.e2e.ts",
}

DOC_ROOTS = ("docs/", "evidence/", "artifacts/", "prototypes/", "tracker/", ".agents/", ".claude/", ".cursor/", ".scratch/")
DOC_FILES = {"README.md", "AGENTS.md", "CLAUDE.md", "PRODUCT.md", "CONTEXT.md"}
API_E2E_ROOTS = (
    "supabase/functions/mira-generation/",
    "supabase/functions/mira-history/",
    "supabase/functions/_shared/",
    "tests/mira-provider-system.e2e.ts",
    "tests/mira-history-system.e2e.ts",
    "tests/fixtures/mira-provider-server.ts",
    "tests/fixtures/mira-phase-e.ts",
    "tests/fixtures/mira-history-system.ts",
    "e2e.mira-api.config.ts",
)


def git_changed_files(root: Path, base: str, committed_only: bool) -> list[str]:
    found: set[str] = set()
    ref_check = subprocess.run(
        ["git", "rev-parse", "--verify", "--quiet", base],
        cwd=root,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if ref_check.returncode == 0:
        diff = subprocess.run(
            ["git", "diff", "--no-renames", "--name-only", "-z", f"{base}...HEAD"],
            cwd=root,
            check=True,
            stdout=subprocess.PIPE,
            text=True,
        )
        found.update(name for name in diff.stdout.split("\0") if name)
    if not committed_only:
        work = subprocess.run(
            ["git", "diff", "--no-renames", "--name-only", "-z", "HEAD"],
            cwd=root,
            check=False,
            stdout=subprocess.PIPE,
            text=True,
        )
        if work.returncode == 0:
            found.update(name for name in work.stdout.split("\0") if name)
        untracked = subprocess.run(
            ["git", "ls-files", "--others", "--exclude-standard", "-z"],
            cwd=root,
            check=False,
            stdout=subprocess.PIPE,
            text=True,
        )
        if untracked.returncode == 0:
            found.update(name for name in untracked.stdout.split("\0") if name)
    return sorted(found)


def is_doc_or_meta(name: str) -> bool:
    return (
        name.startswith(DOC_ROOTS)
        or name in DOC_FILES
        or name.endswith(".md")
        or name.startswith(".github/")
    )


def analyze(files: list[str], include_core: bool = False) -> dict:
    tags: set[str] = {"@core"} if include_core else set()
    reasons: list[str] = []
    full_sim_reasons: list[str] = []
    phone_reasons: list[str] = []

    needs_state_doc = False
    needs_agent_rules = False
    needs_swift_core = False
    needs_backend_check = False
    needs_api_e2e = False
    needs_sql_check = False
    touched_ios = False

    for name in files:
        base_name = Path(name).name

        if name == "docs/state-machines.md" or name.startswith("CreatorContentOS/Mira/Core/StateMachines/"):
            needs_state_doc = True

        if name.startswith("scripts/agent_rules/") or name in {
            "scripts/check-agent-rules.py",
            "scripts/prove-agent-rules.py",
            "scripts/check-state-machine-doc.py",
        }:
            needs_agent_rules = True
            needs_state_doc = True
            continue

        if is_doc_or_meta(name):
            continue

        if name.startswith("CreatorContentOS/Mira/Core/") or name == "Package.swift":
            needs_swift_core = True

        if name.startswith(("CreatorContentOS/", "MiraShareExtension/", "tests/")):
            needs_agent_rules = True

        if name.startswith("supabase/") or name in {"deno.json", "deno.lock"}:
            needs_backend_check = True
            needs_agent_rules = True
            if name.startswith("supabase/migrations/") and "mira" in base_name.lower():
                needs_sql_check = True
                needs_api_e2e = True
            if name.startswith(API_E2E_ROOTS):
                needs_api_e2e = True
            parts = Path(name).parts
            if len(parts) >= 3 and parts[0] == "supabase" and parts[1] == "functions":
                fn_dir = parts[2]
                if fn_dir in PHONE_BACKEND_DIRS:
                    phone_reasons.append(f"{name} ({PHONE_BACKEND_DIRS[fn_dir]})")
            continue

        if name.startswith(API_E2E_ROOTS):
            needs_api_e2e = True
            continue

        if name.startswith("scripts/"):
            continue

        touched_ios = True
        if base_name in PHONE_BOUNDARIES:
            phone_reasons.append(f"{name} ({PHONE_BOUNDARIES[base_name]})")

        if base_name in FULL_SIM_FILES:
            full_sim_reasons.append(name)
            continue

        areas = AREA_FILES.get(base_name)
        if areas is not None:
            tags.update("@" + area for area in areas)
            reasons.append(f"{name} selects {', '.join('@' + area for area in areas)}.")
        else:
            full_sim_reasons.append(name)

    if full_sim_reasons:
        simulator_mode = "full"
        sorted_tags: list[str] = []
    elif tags:
        simulator_mode = "tags"
        sorted_tags = sorted(tags)
    elif touched_ios:
        simulator_mode = "tags"
        sorted_tags = ["@core"]
    else:
        simulator_mode = "skip"
        sorted_tags = []

    return {
        "files": files,
        "needs_state_doc": needs_state_doc,
        "needs_agent_rules": needs_agent_rules,
        "needs_swift_core": needs_swift_core,
        "needs_backend_check": needs_backend_check,
        "needs_api_e2e": needs_api_e2e,
        "needs_sql_check": needs_sql_check,
        "simulator_mode": simulator_mode,
        "simulator_tags": sorted_tags,
        "full_sim_reasons": full_sim_reasons,
        "needs_phone": bool(phone_reasons),
        "phone_reasons": phone_reasons,
        "reasons": reasons,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Select Mira tests for changed files.")
    parser.add_argument("--dry-run", action="store_true", help="Print the recommended commands.")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON.")
    parser.add_argument("--base", default="origin/main", help="Git ref to diff against.")
    parser.add_argument("--committed-only", action="store_true", help="Ignore uncommitted working-tree edits.")
    parser.add_argument("--include-core", action="store_true", help="Also include @core in tag selection.")
    parser.add_argument("--files", nargs="*", help="Analyze explicit file paths instead of git diff.")
    args = parser.parse_args()

    root = Path(__file__).resolve().parent.parent
    files = args.files if args.files is not None else git_changed_files(root, args.base, args.committed_only)
    plan = analyze(files, include_core=args.include_core)

    if args.json:
        print(json.dumps(plan, indent=2))
        return 0

    for reason in plan["reasons"]:
        print(reason, file=sys.stderr)

    if plan["simulator_mode"] == "full":
        print(
            f"Full simulator list for shared or unknown files: {', '.join(plan['full_sim_reasons'])}.",
            file=sys.stderr,
        )
        selection = ""
    elif plan["simulator_mode"] == "tags":
        selection = "--tag " + ",".join(plan["simulator_tags"])
    else:
        print("No iOS UI files changed. Simulator run can be skipped.", file=sys.stderr)
        selection = "--tag @core"

    if plan["needs_phone"]:
        print(f"Phone check needed: {'; '.join(plan['phone_reasons'])}.", file=sys.stderr)
    else:
        print("Phone check not needed for these changes.", file=sys.stderr)

    if args.dry_run:
        if plan["simulator_mode"] == "skip":
            print("Simulator: SKIP (no iOS files changed)")
        elif selection:
            print(f"scripts/mira-sim-pair.sh {selection}")
        else:
            print("scripts/mira-sim-pair.sh")
        if plan["needs_api_e2e"]:
            print("npx e2e run --config e2e.mira-api.config.ts")
        if plan["needs_phone"]:
            print("Phone: NEEDED (run 5-min manual check + scripts/mira-phone-smoke.sh --keep-before-only)")
        else:
            print("Phone: SKIP")
        return 0

    if selection:
        print(selection)
    return 0


if __name__ == "__main__":
    sys.exit(main())
