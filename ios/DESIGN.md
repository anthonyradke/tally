# Tally for iPhone

## Tally 5

The daily question is how much went out, what came in and what still needs attention. The iPhone reads the
ledger. Balances, posting dates and category totals come from the server. The bank does the typing, a short
check-in resolves uncertain entries, and a keypad handles cash.

- Put one amount first. Place its time range and comparison in the same view. Changing the range changes the
  chart too. Show a loading state or the age of saved data when current figures are unavailable.
- Use a deep ink background with the theme accent for the main plot. A dashed line marks the prior month.
  Use high-contrast system type, tabular amounts, familiar bank and merchant marks and quieter separators.
  Engraved curves on statements and card faces echo banknote printing. Keep those strokes outside chart
  bounds. Retain each person's theme and ticker settings.
- Keep Settings, Ask and Add available across the four tabs. A tap on a ticker balance opens that account.
  Hold the ticker to edit it. With Reduce Motion or VoiceOver, scroll it by hand.

## Screens

- Summary opens on posted spending. Step through days, weeks, months and years. Compare like portions of
  prior periods. On the month chart, a tap pins a day and a drag reads the two lines until release.
  Keep the range control in place as the chart changes. Day shows the last seven days and Week shows the
  calendar week. The marks below the cash flow amounts show the share of income spent. Watch a month as a
  story. Review uncertain entries and accounts in the check-in. Income less spending is left over.
- Activity puts search beside the type switcher. A light pull previews it and a deep pull refreshes.
  Tapping the magnifier expands it and focuses the keyboard. Keep the current selection visible and make
  filters editable even if every account chip is hidden. Group entries by day with statement-style amounts.
- Insights opens on this month's category wheel. Trace the rim to inspect a category and tap the center to
  open its entries. Only positive amounts take up space on the ring. Net totals include credits. In Trends,
  tap a bar or hold and slide to read it. Page by swiping or using the arrows. The category breakdown
  follows the selection down to a single day, including refunds.
- Accounts shows net worth and its components over time. Keep the wallet in today's balances while looking
  back. Expand the stack to see the full faces. One spring controls the spacing and overall height, so tapping
  Stack mid-move reverses it smoothly. Hold and drag a card to reorder it. A tap opens the account with
  its real card or bank colors.
- A merchant's color fades into the background of the entry detail. The same logo leads its row.

## Motion
After Face ID and Apple Pay: quick ease-out curves and critically damped springs, nothing overshoots or wobbles
(`src/design/motion.ts`). Numbers change like SwiftUI's numeric text, and setup ends on
a drawn checkmark. Haptics mark taps (light), commits (success) and refusals (the passcode shake).

## Gestures
- Rows swipe like Mail: left to delete; in the check-in, right to add and left to skip.
- Pending bank rows sit dimmed (55%) above the day cards in Activity and on their account's page, under "Pending"
  instead of a category. They aren't entries yet: no swipe, no menu, never counted. A tap folds out that they're
  added once the bank posts them.
- Press and hold an entry for a preview and a menu: Edit, Ask About This, Select, Delete. Select puts a ring at the
  start of each row of that list (a tap fills it in the tint with a check) and floats a glass bar over the bottom:
  Cancel, how many, and Ask About These (up to 20). Leaving the page ends it. The web preview has no menu: a long
  press starts select mode there.
- Charts that page read on press and hold (as Health's do); a quick swipe pages.
- Holding delete on the keypad keeps deleting, faster the longer it's held.

## Ask
- A sheet like Settings, opened from the speech-bubbles button on any tab: the conversations newest first (swipe
  left to delete, with Undo), New Question, and a few questions to start from.
- Since 4.8.0 the chat follows T3 Code's (THIRD_PARTY_NOTICES.md) in structure, density and motion, in Tally's
  colors: the question in a gray bubble on the right (80% wide at most), the answer as plain 15 pt text (simple
  markdown: bold, lists) under its work log, never a bubble.
- The work log: one 24 pt row per step, a muted symbol and a label made from what it looked up ("Searching entries ·
  Chipotle, Nov 2026"). A running row shimmers (a soft band sweeps the label, rests, sweeps again) with a small
  spinner at its end, then shows its time and a check. Thinking is a row too ("Thinking", then "Thought"). Under a
  running answer, "Working for 12s" over a hairline. Finished, the log folds into one line ("Used 3 tools · 4s")
  with a chevron that turns as it opens; past answers keep it.
- A new question opens on what Ask does and four questions to start from, in the middle of the space.
- A change Ask suggests is a compact card under the answer: one title line with how many entries, a few of them, and
  Apply. Applied, the card says so with Undo, and a notice offers Undo too. Nothing changes until Apply.
- The input is a rounded card on the keyboard; its arrow lights up in the tint when there's text and turns into a
  red stop while an answer is being written. Offline it says Ask needs a connection: questions are never queued.
- Entries can come attached to a question, like a quoted message ("Ask about this"): compact chips across the top
  of the input (a tint bar like a reply's, the name, then the day and amount), each with a small remove button, and
  the placeholder says what it's about. Sent, they sit over the question's bubble on the right (three, then "+N
  More"); a chip opens the entry inside the Ask sheet, where its links to other pages are left out. A new question
  with entries starts from questions about them, and offers "Add to Conversation" for the conversation looked at in
  the last half hour.
- In the web preview, rows and paragraphs appear without their entering animations (Reanimated takes them out of
  the flow there), and SF Symbols are line stand-ins (`design/ui/glyphs.tsx`).
