# Design: Tally for iPhone

**Since 4.0 (2026-11-25).** Tally should feel like an app Apple made that happens to know your money: system
colors, text styles and controls, inset grouped lists, Liquid Glass bars, and one signature per screen. Changes to
anything below get written here first.

## Principles
- **The bank does the typing.** Bank rows arrive on their own; Tally adds what it's sure of and asks about the rest
  in the check-in. The keypad is for cash and money between people.
- **One number first.** Each root screen opens on a single large figure (the month's spending, net worth, a
  balance) with what it means underneath in one short line.
- **Short words.** Titles in title case, one-line footers, no explanations a person wouldn't need twice. Settings
  lists use small gray headers.
- **Real logos.** Every entry leads with its merchant's or bank's logo, or the category's symbol white on its color.

## Color
- System colors for categories and states, light and dark (`src/design/theme.ts`).
- Tally's own tint, a deep emerald (`TINT`), for everything tappable and for money coming in, the way Notes is
  yellow and Health is pink.
- Brand colors where a brand is the subject: a wash at the top of an entry's page, and each account's card.

## Signatures
- **Rings** on Summary: this month's spending against a usual month outside, and inside where a usual month is by
  today (what earlier months had spent by the same day, so rent on the 1st is in both). Outer ahead of inner means
  spending faster than usual; the outer ring turns orange, then red past a full lap. With no earlier month, the
  inner ring is the share of the month gone.
- **This month against last** on Summary, under the rings, after Stocks: this month's spending added up day by day
  as a tint line ending on today's dot, last month's in gray behind it. Press and hold to read a day; the figure
  and its one line ("$170 less than last month by the 12th") follow the finger with a tick a day. It's the first of
  a row of pages (the week is the second) with page dots under them; the last page looked at stays.
- **Wallet** on Accounts: cards and bank accounts stacked as cards in their banks' colors, the account name and
  last four digits on the face, or a picture of the real card. A card zooms open into its page (iOS 18 zoom).
- **Ticker** on Accounts, under net worth: net worth and every account on one line drifting right to left like a
  market ticker (~30 pt/s), each with a short symbol, its balance and the month's move (green when it's good for
  you, so a card or loan going down is green). Touch stops it and a drag scrubs it; it starts again a moment after
  letting go. With Reduce Motion or VoiceOver it's a row to scroll by hand.
- **Trends** on Insights, after Health: a grid with its scale on the right, a dashed average, bars that dim
  around the one under the finger, and a swipe to page through time.
- **Brand wash** on an entry's page, fading from the merchant's color into the background.
- **Mail's switcher** on Activity: the chosen filter widens into a colored capsule; a swipe across jumps to the
  first or last. The capsule moves the instant the finger lifts. The list follows it sideways: the old screenful
  drifts 28 pt away from the side the capsule moved toward and fades while the new one comes in from that side, both
  on screen at once, the first rows a beat ahead (~320 ms, a critically damped curve). Never a blank frame: a filter
  not loaded yet comes in as gray placeholder rows that pulse softly, then crossfade to the real ones in place.

## Motion
After Face ID and Apple Pay: quick ease-out curves and critically damped springs, nothing overshoots or wobbles
(`src/design/motion.ts`). Numbers change like SwiftUI's numeric text, rings draw in from the top, and setup ends on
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
- A sheet like Settings, opened from the speech-bubbles button on Summary: the conversations newest first (swipe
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
