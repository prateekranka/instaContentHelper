# Tell her when Mira is done learning

The Home card uses posts copy for a photos-only run. Opening What works for you or tapping Not now clears the card on that device. The app compares saved point text before showing another card. It ignores changes in order and in example links.

The app asks for notification permission when the creator taps Allow on the history consent screen. The local notification uses the card title and opens the summary. The app checks status on foreground entry. It also submits an app refresh request when it enters the background. iOS controls when this request runs. [Apple background task documentation](https://developer.apple.com/documentation/UIKit/using-background-tasks-to-update-your-app)

Profile opens Ask Mira to save an answer in the existing themes field for a creator with no niche. The current API cannot save that input on an already-approved history job. The weekly niche step therefore cannot start from this app change alone. The existing server also returns the processed Reel cursor, which can include skipped Reels. The app displays that cursor as the Reel count and uses zero processed posts with a newer summary to identify a weekly result. The fixtures verify the copy and the change in points. The existing status cannot prove either deduction for every live result.

The app entry registers the background task and notification delegate during launch. The existing sheet router opens the summary from Home and from a notification. Ask Mira saves the answer to the same profile field as Themes you care about.

## Physical iPhone checks

The phone round needs to check iOS permission, a delivered notification, tap routing from a cold launch, and background refresh. History consent that predates Lane G does not ask for notification permission on upgrade. The completion card can appear on the next foreground status check.

## Build and simulator evidence

Xcode 27.2 built the Debug simulator app for arm64 and x86_64. The built plist contained the matching refresh identifier and the fetch background mode. The verification build used distinct app and extension bundle IDs. The eight rule checks passed. The proof rejected 19 historical source violations.

TesterArmy 0.15.2 ran 25 selected `@history` and `@core` cases on both Sim Guard iPhones from 09:41:45 to 09:53:58 IST on 1 December. The pair reported 23 passes and two failures. A consent test tried to scroll to a reason line that was on screen. The existing Ghost Reel test failed its first clip pixel assertion. Both simulators released their leases.

The focused rerun used the same Debug app on Sim Guard iPhone 1 from 09:55:48 to 09:57:39 IST. Both cases passed with zero skips. The photos-only test checked the reason line directly. The existing Ghost Reel case passed on retry. Across both reports, all 25 selected cases have a passing result. All three new Lane G scenarios passed.

The photos-only screenshot shows “She read 126 posts and watched 0 Reels.” The denied-permission fixture kept the Home card available. Not now persisted across launch. Reordered weekly points kept the card dismissed. A new point brought the card back. The other scenarios verified the Reels title and count, the summary route and dismissal, and saving a niche through Ask Mira.

Reproduce the two runs from the repository root. Set `MIRA_DEBUG_APP` to the Debug verification build.

```sh
scripts/mira-sim-pair.sh --app "$MIRA_DEBUG_APP" --tag @history,@core
scripts/mira-sim-pair.sh --sims 1 --iphone 1 --app "$MIRA_DEBUG_APP" --tag @history,@core \
  --grep '^(E6 denied notifications|Ghost Reel plays one matched clip)'
```

The Lane G run directory contains the reports, cleanup logs, six screenshots, and the 21.8-second simulator recording. All simulator data came from fixtures. The run made zero live AI calls.
