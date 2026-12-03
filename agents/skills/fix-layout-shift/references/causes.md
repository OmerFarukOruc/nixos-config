# Causes and fixes

Find the row whose sign matches the report entry. The fix column gives the form of the fix; write it in the project's own components and tokens.

| Cause | Sign in the report or the video | Fix |
| --- | --- | --- |
| Data arrives into no reserved room | everything under a list, card or banner moves down when a request answers | a skeleton with the row count and row height of the content, or `min-height` on the slot; for a count nobody can know, reserve the usual size and let the rest scroll inside |
| A loading state smaller than the page it stands for | the whole main column jumps once | draw the frame, the title and the section headings at once and put the skeleton inside them |
| A message that takes its room when it appears | a refusal, a validation error or a card pushes the form or the list | float it over the content, or reserve a line for it that is empty until it is needed |
| An image, video or iframe with no size | content jumps when the media loads | `width` and `height` attributes or `aspect-ratio`; for an embed, a slot of its final size |
| A web font replaces the fallback | every text block shifts by a few pixels at once | a fallback `@font-face` with `size-adjust`, `ascent-override` and `descent-override` matched to the web font; preload the face the first screen uses |
| A font or theme the user stored is applied after the first paint | one shift right after load, only with a setting that is not the default | set the attribute in a script in the document head before the first paint |
| Text that changes width | a button resizes at Save to Saving; the text beside a number moves as it updates | a fixed or minimum width from the longest label; `font-variant-numeric: tabular-nums` on numbers |
| A state that adds size | a row moves on hover, focus or selection | keep the border at its full width in every state and change its colour; `outline` or `box-shadow` in place of a wider border; bold through a hidden copy of the label that reserves the bold width |
| The scrollbar comes and goes | the page moves sideways by about 15 px when content grows past the screen or a dialog locks scrolling | `scrollbar-gutter: stable` on the scroller |
| A title or bar whose content arrives later | the line under it moves when the title, a count or an action appears | give the line its height before the content arrives |
| Content rendered on the server differs from the first client render | a jump at hydration | render the same markup on both sides and read client-only state in the head script |
| Content inserted above what the user reads | reading place moves when earlier items load | insert below or keep the scroll anchor; `overflow-anchor` stays on |
| A third-party slot | an ad, a consent notice or a chat button pushes the page | a reserved slot or an overlay; it cannot be fixed fully from the app's code |

`shifts.mjs` starts its browser with classic scrollbars shown, so it can measure the scrollbar row. A browser suite that runs headless hides them by default, so a guard step for that row starts its own browser without `--hide-scrollbars`.
