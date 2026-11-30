# E6 Instagram history

Lane D starts from main at `378a60a`. Times are India Standard Time on 30 November 2026.

## App

- An Instagram connection and general AI permission allow Mira to ask for separate history consent. **Not now** keeps Home available and starts no history job.
- Home and Profile show the server's reading count. The app can close after **Allow**. The scheduled worker continues with the current step.
- **What works for you** opens from Profile and My Brand. Every point has a link to one of the creator's posts. **Change this** accepts text or voice through Ask Mira. The creator reviews the new wording and saves it.
- If Instagram denies comment access, Mira records the skip and continues. Profile offers **Reconnect Instagram**.

## Server

- The job saves its stage and claim in Postgres. It reads the creator's paginated media and available insights. It samples up to 12 comments per post. The server drops identity fields, email addresses and handles. It clears working comment text after analysis or when consent is withdrawn.
- Own Reels need seven full days before ranking. Mira compares watch time divided by length, shares per reach, and likes per reach against the creator's medians in that order. Saves and then comments break ties. A missing metric contributes no difference from the baseline. The watch list deduplicates any overlap between the top 10 and bottom 10.
- Mira suggests niche accounts from handles in the creator's niche words and matching captions, plus the editable starter list. The starter list is empty. This lane verified no real handles. The creator approves the available suggestions as a group, with a limit of 30. The first run continues after one day if she leaves the suggestions open.
- For approved accounts, Mira compares median Reel views in the last 14 days with followers and the median views on older Reels. It combines the two ratios with their geometric mean. Recent likes per view break ties. The top five accounts can each contribute their five highest-viewed recent Reels.
- A private worker handles media and local transcription. It removes temporary media before returning. Only selected frames, spoken words, and text and metrics needed for the analysis reach OpenAI. Third-party Reel notes contain general patterns. The job saves no third-party video, Reel ID, caption, transcript, or link. The approved pool saves public Instagram handles.
- Postgres stores the summary as a companion to the brand document. **Change this** checks the revision before it saves. A refresh preserves a creator-edited summary. `pickIdea`, `script` and `reviseScript` use the saved guidance under current consent.
- The initial run reads the history once. Daily work processes new posts and Reels that have reached seven days. Weekly work refreshes the approved niche pool.

## Cost cap

The server settings default to **45 Reel note requests, six frames per Reel, and one summary request per run**. The first run can watch up to 20 own and 25 niche Reels. A missing video falls back to available caption and numbers for an own Reel. A niche Reel with no media is skipped. Calls already reserved stay counted after an interruption. The media worker transcribes locally with Whisper, so transcription uses no provider call.

## Local checks

| Check | Result |
| --- | --- |
| Xcode 27.2 Debug simulator build | Passed. Initial build 17:08:40–17:13:15. Final incremental build 18:50:18–18:50:27. |
| Deno backend type check | Passed. Includes the Edge Function and the private media worker. |
| Repository SQL check | Passed on isolated Postgres 17. The check applied the history migration. |
| History SQL assertions | Passed. Checked the consent gate, exclusive claims, comment cleanup, stale lease rejection, pool, revision-safe edits, caps and grants. |
| Source rules and rule proof | Eight groups passed. The proof rejected 19 historical source violations. |
| State document and TLC | 26 Swift enums, 137 cases, zero mismatches. TLC passed seven positive cases and 14 expected violations. The history model visited 314 distinct states. |
| TesterArmy provider fixtures | Five passed. Ideas and words received the edited summary for the allowed account. Declined and different accounts sent no history guidance. |
| Private media worker | A synthetic 4.17-second Reel produced six JPEGs and a locally recognized phrase. Worker route and subprocess cancellation checks passed. |

## Simulator fixtures

TesterArmy 0.15.2 ran all 12 selected scenarios on Sim Guard iPhone 2 with iOS
27.2. iPhone 1 was booted without a lane lease. The three runs used separate
fixture sessions. The runner released iPhone 2 and restored its keyboard setting.

| Run | Start | Wall time | Selected result |
| --- | --- | --- | --- |
| Initial | 18:02:49 | 476 s | 6 passed, 6 core runner errors |
| Point tap and neutral consent color | 18:28:12 | 631 s | 7 passed, 5 core runner errors |
| Scoped history presentation and original core tap | 18:50:27 | 478 s | 6 passed, 6 core runner errors |

All five history scenarios passed in every run. The final run passed consent,
progress on both screens, completion on relaunch, **Not now**, missing comments,
Ask Mira corrections, and pool approval. The existing reconnect scenario also
passed. The fixture advanced the simulated read while the app was closed.

In part 1, six core cases reported `ENGINE_FAILURE` after XCTest tapped
**Make today's Reel**. Each failure screen showed **Today's ideas**. Both a
point tap and a change to the history presentation reproduced the runner error.

TesterArmy captured nine screenshots in part 1. The draft includes a
13.5-second recording from its consent and reading-progress flow.

### Part 2 core runner repair

The six core cases also failed on `origin/main` at `378a60a`. They ran on Sim
Guard iPhone 2 from 19:49:45 to 19:55:31 IST with the same agent-device `0.21.20`
runner as part 1. All six taps opened **Today's ideas**. After each tap, XCTest
tried to read the **Tell Mira** field from the previous screen and invalidated
the runner session.

The Deno backend check had replaced the local TesterArmy links. The mobile
engine and CLI both used `0.21.20`, while the npm lockfile specified `0.21.42`.
`npm ci` restored `0.21.42` in both places. The shared simulator launcher now
checks both versions against the lockfile before taking a lease. A check with
the stale installation exited before taking a lease and gave the repair command.

The Debug build of `378a60a` passed from 19:41:02 to 19:43:40 IST. The Debug build
of the PR app source at `1ffc030` passed from 19:44:49 to 19:45:09 IST. The PR
follow-up changes the simulator launcher. Eight source rule groups passed, and
the rule proof rejected all 19 historical violations.

The full `@history,@core` selection passed on Sim Guard iPhone 2 from 20:19:45
to 20:29:24 IST with TesterArmy `0.15.2` and agent-device `0.21.42`. All seven
core cases and five history cases passed, with zero failures or skips. The run
used the launcher at `e2d28b7` and made zero live AI requests. Cleanup restored
the keyboard preference, stopped the runner, and released the lease.

The baseline report is in the lane's `main-378a60a/work/evidence/mira-sim-pair/20261130T141945Z.kBLbil`.
The full report is in `repo/work/evidence/mira-sim-pair/20261130T144946Z.SXujnH`.
Nine history screenshots from the full run are in `shots/part-2/`.

## Live review

This lane made zero live OpenAI requests. The live media host, scheduled worker, Meta permissions, live first run, App Review and physical iPhone round remain pending. Meta documents the Business Discovery Facebook User access token requirements. Confirm the current Unified Login grant with a tester before relying on niche results. Own-history analysis can continue without niche data. [Meta Business Discovery](https://developers.facebook.com/documentation/instagram-platform/instagram-graph-api/reference/ig-user/business_discovery)

The live procedure is below. Bobby must review the OpenAI data change before shipping.

## 1. Review the OpenAI data change

Before E6, Mira's existing generation routes send approved creative requests to the configured provider. There is no Instagram history watch or summary call.

After E6, the new consent allows Mira to send selected Reel captions, comment text, metrics, up to six JPEG frames, and the spoken words to OpenAI for history analysis. The private worker transcribes audio and removes temporary media before returning. OpenAI receives no full video, audio file, or commenter identity fields. Regular idea and words requests can include the saved summary points under general AI permission. They keep the existing provider selection.

The first run permits at most 45 Reel note requests and one summary request. Verify this disclosure and cap before shipping.

## 2. Prepare the media worker

Follow `supabase/history-media-worker/README.md` at the approved commit. Provision the isolated runtime, the local Whisper model and a RAM-backed working directory. Route an authenticated HTTPS `POST /extract` to the private worker. Verify extraction with a synthetic clip before any creator run.

Set `MIRA_HISTORY_MEDIA_URL` and `MIRA_HISTORY_MEDIA_TOKEN` on the Edge Function. Set `MIRA_HISTORY_TICK_TOKEN` to a different random secret of at least 32 characters. Reuse the project's `OPENAI_API_KEY`. If changing the history model, set `MIRA_HISTORY_OPENAI_MODEL` to the approved image-capable model. Use the project's private secret input method.

## 3. Apply the database and function changes

Run from the approved release checkout. Inspect the dry-run list before applying it. It must contain the expected E6 migration `20261130174000_mira_instagram_history.sql`. Stop for any unrelated pending migration that has no release authorization.

```sh
export MIRA_E6_PROJECT_REF=zogvvrxhiwozjmufvddu
supabase link --project-ref "$MIRA_E6_PROJECT_REF"
supabase db push --dry-run
supabase db push
supabase functions deploy mira-history --project-ref "$MIRA_E6_PROJECT_REF" --no-verify-jwt
supabase functions deploy mira-generation --project-ref "$MIRA_E6_PROJECT_REF"
supabase functions deploy instagram-connect --project-ref "$MIRA_E6_PROJECT_REF"
supabase functions deploy instagram-disconnect --project-ref "$MIRA_E6_PROJECT_REF"
supabase functions list --project-ref "$MIRA_E6_PROJECT_REF"
```

The history route checks the device token for app calls and the separate tick token for scheduled calls.

Confirm the limits without reading private data.

```sql
select watch_limit, frame_limit, summary_limit
from public.mira_history_settings;
```

## 4. Start the background schedule

Enable the Supabase `pg_cron` and `pg_net` extensions. In Vault, create `mira_history_tick_token` with the same value as `MIRA_HISTORY_TICK_TOKEN`. Create `mira_history_tick_url` with value `https://zogvvrxhiwozjmufvddu.supabase.co/functions/v1/mira-history`.

Run the SQL below once. If the job already exists, update the same named job.

```sql
select cron.schedule(
  'mira-history-tick',
  '* * * * *',
  $job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name = 'mira_history_tick_url'),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' ||
        (select decrypted_secret from vault.decrypted_secrets where name = 'mira_history_tick_token')
    ),
    body := '{"action":"tick"}'::jsonb,
    timeout_milliseconds := 10000
  )
  $job$
);
```

Verify the schedule is active. Confirm an authenticated tick returns HTTP 202 and an unsigned tick returns HTTP 401. Disable the named job if the pilot must stop.

## 5. Edit the existing Meta login configuration

1. Open the Mira app in Meta for Developers.
2. Open **Facebook Login for Business → Configurations**. In the Unified Login setup, open **Configure your app** for the same configuration.
3. Edit configuration **1056933757389136**. Keep `instagram_basic` and `instagram_manage_insights`.
4. Add `instagram_manage_comments` and `pages_read_engagement`. Save the configuration. Keep its ID, redirect URI, and existing token and asset settings.
5. Keep this round limited to approved app-role testers. Existing testers reconnect from Profile to receive a new grant.

Check Business Discovery with a tester's actual token. Meta documents its Facebook User access token requirements. If the existing Unified Login token cannot use it, record the own-history fallback. Escalate a separate login design decision before changing the token type or permissions again. [Meta Business Discovery reference](https://developers.facebook.com/documentation/instagram-platform/instagram-graph-api/reference/ig-user/business_discovery)

## 6. Run the first live pilot

1. Use a consenting tester's professional Instagram account. Confirm general AI permission first.
2. With the old grant, select **Not now** on the history consent. Confirm no history provider dispatch. Confirm Home still works.
3. Open **Read your Instagram posts** in Profile. Select **Allow** and record the start time and the job's run ID privately.
4. Close Mira while the job reads. Confirm the scheduled worker advances the same run. Confirm that a denied comments call records `mira_history_comments_skipped` and the job advances.
5. Reopen Mira. Check progress and the summary when it is ready. Verify each example opens a post from the connected creator.
6. Reconnect with the new grant. Confirm comment access and Business Discovery for approved accounts. Verify the prompt clears if Meta grants access.
7. Check the first run's `watch_count` and `summary_count` against the provider dispatch log. Confirm 45 or fewer note attempts, one or fewer summary attempts, and six or fewer frames in any note.
8. Check that private media workspaces are empty after extraction. Verify the summary can be edited and a later idea and words request uses the edited point.
9. Verify the next daily and weekly runs separately. Keep the approved pilot cap and report actual calls and elapsed time.
