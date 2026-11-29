# Mira multi-line text box failure modes

| Failure mode | Required behavior |
| --- | --- |
| XCTest gets two automation types for the same box. | XCTest sees one editable control. Taps, fill, and Return work in the same driver session. |
| The placeholder disappears or covers entered text. | An empty box shows the title. Entered text hides it. Clearing the box restores it. |
| Return inserts a line break or leaves focus in the box. | The keyboard shows Done. Return closes the keyboard and preserves the text. |
| Wrapped lines clip or expand the page without a limit. | The box grows from two to ten lines. Longer text remains accessible within the box. |
| Opening the keyboard moves the box outside the visible page. | The active text and page actions remain reachable in the keyboard-aware frame. |
| Focus moves to the wrong box or stays in both boxes. | Each tap focuses its intended box. The previous box keeps its text. |
| A view refresh drops text or replaces the cursor position. | Normal updates preserve draft text, input selection, and typing. |
| Styling changes the field or keyboard contrast. | The app keeps the black, white, and gray palette and existing field styling. |
| VoiceOver reads the placeholder twice or loses the field name. | VoiceOver reads the same accessible label on one editable control. |
| An identifier moves to a non-editable view or gains a second owner. | Existing identifiers select the intended editable controls. The accessibility_identity rule passes. |
| A fix changes keyboard or focus behavior on the phone. | The phone retains its existing input behavior. This task's simulator runs cannot verify it. |

The planned checks use TesterArmy e2e on Sim Guard iPhone 1.
