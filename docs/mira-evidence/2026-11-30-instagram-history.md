# Mira Instagram history

Mira reads a creator's Instagram history after separate consent. The creator
can review and edit **What works for you**. Mira uses the saved points for
ideas and words when the creator also permits AI use of her Instagram results.

## Server and phone

- The server reads posts, available insights and comment text. It drops
  commenter identity fields. If Meta denies comment access, Mira continues
  and offers **Reconnect Instagram**.
- The ranker excludes Reels younger than seven days. It compares average watch
  time divided by Reel length, shares per reach, and likes per reach against
  the creator's medians in that order. For her mature Reels with watch-time insights, the server reads the movie container’s duration using bounded byte ranges. A server that returns the whole file is rejected. For Reels without a known length, the
  ranker uses the available engagement signals. The first watch list has up
  to 10 top and 10 bottom Reels with duplicates removed.
- The creator can approve suggested niche accounts. The editable starter list
  is empty. This lane verified no real handles. The server can pick five
  recent Reels each from five approved accounts.
- Mira gets a fresh Meta CDN link for the current Reel. Meta controls its
  expiration. The phone processes one Reel at a time when Mira is open.
  iOS chooses the network and can use cellular data when allowed. The
  download honors Low Data Mode and has a 100 MiB limit.
- The phone extracts up to six JPEGs in a 480-pixel bounding box across the
  Reel. When local speech recognition is available and allowed, the phone
  reads the spoken words. Mira writes downloads to its temporary Reel
  directory. It deletes the media before submitting and clears leftovers
  from the same directory at launch.
- The phone sends the pictures and any words to the existing history
  function. The function uses the associated caption, comment text and
  metrics where available. OpenAI receives no video or audio. Mira saves
  general pattern notes for other creators. Their video stays off the
  server, and the app never shows it.
- Home and Profile show the current Reel count. The server records each
  accepted position. After the app closes, an unsubmitted position is
  available again on the next launch. A missing or oversized download advances the count. A temporary outage keeps the same position.
  An own Reel can still yield a text-only note. A niche Reel with no evidence
  is skipped.

The server limits each run to 45 Reel note attempts, six pictures per Reel
and one summary attempt. A reserved attempt stays counted after interruption.
Daily and weekly server schedules continue to read newly available data. The
phone needs to be open for each watch phase.

[Apple frame extraction](https://developer.apple.com/documentation/avfoundation/creating-images-from-a-video-asset) · [Apple on-device speech requirement](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition)

## Part 3 local checks

Times are IST on 30 November 2026. All provider calls in this round used
fixtures. The live OpenAI request count was zero.

| Check | Result |
| --- | --- |
| Xcode 27.2 Debug simulator build | Passed from 21:14:15 to 21:14:25. |
| Deno backend type check | Passed at 20:52:48 with Node module linking disabled. |
| Isolated Postgres 17 | Repository SQL check passed. Additional assertions passed for consent upgrade, link removal, cursor ownership, replay, caps, withdrawal and lease expiry. |
| History route probe | Eight loopback checks passed. The route accepted an uppercase phone run ID for a repeat submission. It rejected a different run, audio, video, oversized input, extra pictures, and missing device authentication. |
| TesterArmy provider fixtures | Nine passed. The selected-account scenario verified guidance in ideas and words. |
| Source rules and state tables | Eight groups passed. The rule proof rejected 19 historical violations. The state check found zero mismatches across 26 Swift enums and 137 cases. |
| TLA+ | Seven positive configurations and 14 expected violations passed. The history model reached 264 distinct states. |

## Part 3 simulator evidence

TesterArmy 0.15.2 with agent-device 0.21.42 ran `@history,@core` on Sim Guard
iPhone 2. The run passed all eight history and seven other core cases from
21:14:26 to 21:24:44 IST. Zero cases failed or skipped.

- Closing Mira during a partial download left the cursor at Reel 2 of 3.
  Reopening requested that Reel again. The fixture received one submission
  per position and observed a maximum of one active download.
- An HTTP 404 produced an empty submission. The next Reel yielded six JPEGs.
- Fixture speech denial yielded six distinct JPEGs and omitted the words
  field. The fixture accepted only the defined request fields.

The first install rejected a build override that assigned both targets the
same bundle ID. The final build used the scheme's separate app and Share
Extension IDs. The passing run restored the keyboard setting, stopped the
runner and released the lease.

`work/evidence/mira-sim-pair/20261130T154427Z.oSaqyf/summary.md` contains the
per-case times. The lane's `shots/part-3/` directory contains 11 screenshots.
The run captured the consent and Reel watch screens on Home and Profile.

## Earlier simulator evidence

Part 2 restored agent-device 0.21.42 from the npm lockfile after a Deno check
changed the local runner links. The simulator launcher now verifies the CLI
and mobile engine versions before taking a lease. The repaired run passed
seven core cases and five history cases from 20:19:45 to 20:29:24 IST.

## OpenAI disclosure and live checks

Before E6, regular generation routes sent approved creative inputs to Mira's
configured provider. After separate E6 consent, the history function sends
selected captions, comment text, numbers, pictures and spoken words to
OpenAI. Regular generation can receive saved guidance as part of its
existing request.

Bobby's review is required before shipping the data change. The physical
iPhone round covers actual on-device speech recognition, Wi-Fi and cellular
behavior, and temporary media cleanup across interruption and launch. Live
Meta permissions, Business Discovery, scheduling and OpenAI dispatch also
remain to be verified.

## Independent review on 30 November

The original review head was `e5d9e8f`. Choosing Allow or editing a point now checks the Instagram connection displayed on the phone. The database rejects choices for a connection that has changed. Pool approval uses the exact list that the creator reviewed. Refusal opens Home immediately and retries when connected. A revision conflict keeps her draft. The summary has one main Ask Mira button.

The database checks the current creator, member role, consent and job lease. It reserves against the current settings. A new consent decision invalidates outstanding phone submissions. Instagram connection changes and history permission changes commit together. A daily refresh requests only newly published or newly eligible posts. Live releases need the additional `20261130190000_mira_history_review.sql` migration.

Before the review, a normal generation request could receive history guidance even after the creator declined AI use of her Instagram results. After the fix, an ideas or words request needs both permissions. The history watcher still sends only the consented pictures, spoken words and accompanying text and metrics to OpenAI. It sends zero video or audio files. The default limits remain 45 Reel note attempts, six pictures per Reel and one summary attempt.

Three TesterArmy system cases drove the production history route, authentication and SQL through PostgREST on isolated PostgreSQL. Synthetic Graph, CDN and provider replies supplied the external data. The cases verified retention ranking, the seven-day filter, missing comment permission, removal of author fields, approved niche selection, stale consent tickets, saved edits and replay costs. With the watch and summary limits each set to one, replaying a submission left both counters at one. The note accepted one JPEG and rejected three at a configured two-picture limit. One further TesterArmy case inspected actual generation payloads for six combinations of account, operation and permission. All four cases passed.

The repository SQL check passed on isolated PostgreSQL 17. The backend type check passed. All eight source-rule groups passed, and all 19 historical violations were rejected. All 26 Swift state enums matched the 137 documented cases. TLC passed seven positive models and fourteen expected violations.

The simulator report checker now compares the selected cases with those reported by the shards. In a replay of a genuine result, the old checker accepted a skipped, missing or duplicated case. The revised checker rejected each altered report and accepted the unaltered one.

`tests/fixtures/run-mira-history-system.sh` reproduces the three database-backed cases with local PostgreSQL and PostgREST. Their dedicated report is `work/evidence/mira-history-system.lLDYdU/report/report.json`. Hosted backend checks without that local setup skip those cases.

The simulator recording shows the creator selecting a point, entering new words and finding the correction after reopening the app. The checked excerpt is 17.4 seconds at 720 × 1566 pixels.

Two lower-severity issues remain. An unanswered account list can delay the creator’s own summary by up to 24 hours. If the app terminates before she saves a correction, the unfinished sentence is lost.

The Debug build passed from 21:36:46 to 21:39:02 IST. The independent simulator run passed 18 of 18 selected scenarios from 21:39:46 to 21:51:21 IST. Eleven covered history. Seven covered the existing Reel flow. The suite reported zero skips. Sim Guard released iPhone 2 after the run. The report is `work/evidence/mira-sim-pair/20261130T160946Z.6RQSyq/summary.json`.
