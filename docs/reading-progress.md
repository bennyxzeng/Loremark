# Reading progress and skip-ahead protection

How the app knows how far the reader has actually read, so Story Map and Ask never use text they
skipped. It covers where the code is, how it works, and why it was built this way. The tracker,
dialog and bar came in [#136](https://github.com/bennyxzeng/Loremark/pull/136) (issue
[#53](https://github.com/bennyxzeng/Loremark/issues/53)), and Story Map and Ask go by the boundary
since [#149](https://github.com/bennyxzeng/Loremark/pull/149).

## What it does

- **The boundary.** The app keeps where you are (`current`) and the furthest you got (`furthest`),
  and also a **knowledge boundary**: how far you have read. Turning pages moves it with you.
  Going back to reread leaves it where it is. Skipping ahead doesn't move it until you say so.
  Story Map, the welcome back, Ask and Catch me up only go up to the boundary.
- **"You skipped ahead".** A jump too far past the boundary, like a contents jump or a search
  result, pops up a dialog: *Count what you skipped as read? Story Map and Ask only use what
  you’ve read.*
  - **Keep reading** stays put without counting the skip, like when you're looking something up.
    Closing the dialog does the same.
  - **Go back** returns to where you were just before the jump.
  - **Count as read** moves the boundary to where you are.

  It asks only once, when you go from not being ahead to being ahead. Reading on or jumping again
  while a jump waits doesn't ask again.
- **Fast flipping.** Flipping through 5 pages past the boundary, each under 2 seconds, doesn't
  count them as read. The boundary goes back to where the flipping began. There's no dialog for
  this, only the bar and the button below.
- **The bar and the Skipped ahead button.** At the bottom, left of the percent, a bar is filled up
  to the boundary, with a marker where you are. While you're ahead, the marker turns green, the
  skipped stretch is tinted, and a **SKIPPED AHEAD** pill shows next to the bar. Tapping either one
  brings back the same dialog.
- **No prompt on reopen.** A book closed while you were ahead opens with the bar and the button
  showing the skip, but the dialog doesn't come back.

## Where the code is

| File | What it does |
| :--- | :--- |
| `lib/reading/text_position.dart` | `TextPosition`: a spine index and a progression from 0.0 to 1.0. It can be compared and saved as JSON, and it doesn't depend on the reader package. |
| `lib/reading/reading_progress_tracker.dart` | `ReadingProgressTracker`: keeps current, furthest and boundary, and decides what is a jump and what is flipping (`updatePosition`, `confirmJump`, `resume`, `pendingJump`, `jumpedFrom`, `flippedAhead`). Pure Dart, no UI. |
| `lib/reading/jump_confirmation.dart` | `loadTracker` reads the saved tracker. For a book read before the tracker existed, it counts everything up to `current` as read and saves that. Also has `JumpAnswer` and the `confirmSkippedChapters` dialog. |
| `lib/reading/passage_extractor.dart` | `PassageExtractor`: whole finished sections up to a boundary. The app doesn't call it right now, since Story Map counts sections its own way (`finishedStorySections`). It's kept with its tests. |
| `lib/reader/reading_position_store.dart` | `reading_state/<book id>.json`. `loadProgress` and `saveProgress` read and write `furthest`, `boundary` and `boundaryTotal` next to `current`. One shared store with a write queue, plus `saved` to wait for the queue. |
| `lib/reader/readium_reader_service.dart` | Keeps each section's page count (`totalPages` from Readium's full locators) in `_sectionPages`. `_emit` puts it on every position. Kevin's file. |
| `lib/reader/reader_position.dart` | `ReaderPosition.sectionPages`. It's neither saved nor compared, since it changes with the font and the screen. |
| `lib/home/book_screen.dart` | The wiring. `_loadProgress` loads the tracker on open, and `_readerMoved` and `_trackProgress` feed it every position. It saves when furthest or the boundary changes, asks once (`_confirmJump`), handles the three answers, and builds the bar and the button (`_progressBar`). `readerService`, `openPositionStore` and `now` can be replaced in tests. |
| `lib/home/read_screen.dart` | `onPositionChanged`, `positionJumps` (used by Go back), and the `progressBar` slot left of the percent. |
| `lib/home/boundary_bar.dart` | `BoundaryBar`: fill up to the boundary, marker for the reader, and the tinted skipped stretch. It can be tapped anywhere along the height of the page buttons. |
| `lib/home/skipped_ahead_button.dart` | `SkippedAheadButton`: the pill. Tappable along the full height of the page buttons but never taller, so the page doesn't move. |
| `lib/story_map/story_map_backend.dart` | `_readingPlace`: the boundary that Story Map, the welcome back, Ask and Catch me up go by. It also gives the reader's position, but only while it is at or before the boundary. Frank's file. |

## How it works

### From Readium to the saved boundary

1. Readium reports every page twice, first as a bare locator and then as a full one.
   `_onLocator` turns it into a `ReaderPosition` (spine index, progression, total) and caches the
   full locator's `totalPages` for that section. `PositionNormalizer` makes a finished section
   exactly 1.0. `_emit` attaches the cached page count as `sectionPages`.
2. `ReadScreen._onPosition` saves `current` and calls `onPositionChanged`, which goes to
   `BookScreen._readerMoved` and gets a timestamp from `now()`. If a position arrives before the
   tracker has loaded, the last one is kept and applied once it loads.
3. `_trackProgress` passes the position to `updatePosition` with its page count, total and time.
   If `furthest` or `boundary` changed, `saveProgress` writes them. If the reader has just gone
   ahead and it's not from flipping, the dialog opens.
4. **Count as read** calls `confirmJump()` and saves. **Go back** sends the Read tab to
   `jumpedFrom` through `PositionJumpController`. Once the reader is back at or behind the
   boundary, `updatePosition` drops the jump.

What `reading_state/<id>.json` holds:

| Key | Written by | What |
| :--- | :--- | :--- |
| `current` | `ReadScreen` | Where you are, with how far into the book. |
| `pageStart`, `pageEnd` | `ReadScreen` | Where the page you're on starts and ends, so Story Map and Ask can go down to the page. |
| `furthest`, `boundary` | `BookScreen`, from the tracker | `TextPosition` JSON. |
| `boundaryTotal` | `BookScreen`, from the tracker | How far into the book the boundary is, for the bar. It's removed when a new boundary is saved without one. |

### From the boundary to Story Map and Ask

`_readingPlace` waits for `store.saved`, then reads `current` and `boundary`:

- **No boundary yet** (state saved before the tracker existed): everything goes by `current`, like
  before.
- **At or behind the boundary** (normal reading or rereading): finished sections go by the
  boundary, and the reader's page is used like before. That's the page start for the map, and the
  page end and page text for Ask. So rereading keeps everything up to the boundary, and Ask still
  sees the page being reread.
- **Ahead of the boundary**: only whole sections finished at the boundary count, and Ask gets none
  of the reader's page. Ask's `limit` is the start of the boundary's section. One exception: a
  boundary on a section's last page counts that page for Ask, the same as if the reader were
  still there. `AskReach.pastBoundary` is set, so if that leaves Ask with nothing, its input says
  *You skipped ahead. Go back, or tap Count as read to ask about this part.* instead of *Read a
  page to start asking*.

The Story Map tab calls `readingProgress` when it loads and each time it opens. The welcome back
(`RecapBackend.prepare`) uses `readingProgress` too. Ask calls `askReach` through `openAskBoundary`
when the tab opens and on every question, Catch me up included. `BookScreen` queues the boundary
save in the same shared store as soon as it changes, and the backend waits for that queue. So
Count as read shows up the next time any of them looks, without reopening the book.

## Thresholds

| Rule | Value in the code | Why |
| :--- | :--- | :--- |
| Too many pages, in the boundary's section or on into the next | more than 10 page turns (`maxJumpPages = 10`) | First tried 2, as the living doc suggests. On the Android emulator, Readium drops page reports when you flip fast, so single page turns show up as steps of 2 to 4 pages. With 2 it asked all the time. A test replays a real run with up to three reports dropped in a row. Replaying a real emulator log gave 0 false asks at 10, and the living doc's example, page 54 to 87, still asks. |
| Too much of a section, when a page count isn't known | more than 0.3 (`maxJumpProgression = 0.3`) | About 10 pages of a typical 30+ page chapter. It's for cases like the first position in a section Readium hasn't given a page count for yet. Not measured as carefully as the 10. |
| Two or more sections on | always a jump | There used to be `maxJumpSections = 2`; it's removed. With it, skipping from the middle of chapter 5 to chapter 6 didn't ask. Now moving into the next section counts the pages left in this one plus the pages into the next, so leaving mid-chapter asks. A whole section in between could be any length, so skipping past one always asks. |
| Fast flipping | 5 pages, each under 2 s (`fastFlipPages = 5`, `fastPageTime = 2 s`) | From two emulator logs. A flipping log had 483 fast pages in 37 runs. N=3 caught 31 runs and let 7 pages count as read, N=5 29 runs and 15 pages, N=8 22 and 56, N=10 20 and 73. A normal reading log (8.7 min, 40 to 90 s a page) only had bursts of 1 to 2 quick pages (overshoot and back), so no N from 3 to 10 triggered. 5 leaves margin over those bursts, and 2 s is far below any real reading time. |

Some details:

- Page numbers come from progression, rounded, since page starts aren't exact fractions. The last
  page reports 1.0, so it is counted from where it starts.
- "Fast" means the page before was on screen for less than 2 seconds. Only pages past the boundary
  count, so flipping back and forth over read pages is rereading. Pages Readium didn't report still
  count, because the turns are counted from the boundary.
- Only a slow page ends a flipping run; going back doesn't. Fewer than 5 fast pages followed by a
  slow one count as read.

## Design decisions

- **Why the boundary is separate from current and furthest.** `current` goes back when you reread,
  so it would hide chapters you already read. `furthest` moves forward on any jump, so a contents
  jump to the last chapter would unlock the whole book (that was INS-01 for search, see the
  [bug log](bug-log.md)). The boundary only moves when you read on or say so, so it's the one line
  that's safe for the AI.
- **Why no dialog for fast flips.** You know you flipped, and you're usually looking for
  something. A dialog after every flip would get in the way. The bar and the button show the skip,
  and the button still lets you count it as read.
- **Why no re-ask on reopen.** You already answered Keep reading or closed the dialog, and asking
  every time the book opens would nag. The tracker picks the jump back up from `current` being
  past `boundary`, so the bar and the button still show it.
- **Why Ask gets no page text past the boundary.** The page you're on is past the boundary, so it
  hasn't been read. The saved page start and end only describe that page and carry no renderer
  progression, so they can't be compared with the boundary or used to cut text at it. So when
  you're ahead, Ask goes only as far as the map: whole finished sections. The one exception is a
  boundary on a section's last page. Everything up to the end of that section is at or before
  the boundary, so no measurement is needed.
- If the store can't be opened, the book still opens and reads, just without the bar.

## Known limits

- The thresholds come from Android emulator logs only. They haven't been checked on iOS, which may
  report pages differently.
- Read tab search goes by where you are and the furthest page you reached this session
  (`pageCutoff` in `lib/search/search_cutoff.dart`), not by the boundary. After a skip it can show
  snippets of what you skipped. It's local only and nothing goes to the AI. That's Kevin's code,
  and there's a TODO there.
- Story Map Update isn't tied to your position: it sends the sections you pick to the AI, wherever
  you are. What the map shows is still cut at the boundary. That's how the Story Map was designed.
- With the boundary mid-chapter and the reader ahead of it, only whole finished sections count,
  since renderer progression isn't a text offset. While you're at the boundary, the map and Ask
  still go down to the page. So if the boundary is partway through the map's first section, Ask
  has nothing after a skip and shows the "You skipped ahead" hint. Fixing that would mean saving
  the boundary page's start and end as well.
- Non-linear spine items count as a section. So turning from one chapter to the next with one in
  between counts as two sections on and asks.
- While restoring, `ReadScreen` reports positions it doesn't save. If Readium first lands at or
  before the boundary on reopen, the waiting jump is dropped, and the dialog may come once the
  saved page is reached. Not checked on a device.
- Killing the app in the middle of flipping can leave up to 4 flipped pages counted as read. Each
  fast page moves the boundary until the run reaches 5.

## Tests

| File | What it covers |
| :--- | :--- |
| `test/reading/text_position_test.dart` | Order, equality, JSON. |
| `test/reading/reading_progress_tracker_test.dart` | Small steps, going back, jumps, `confirmJump`, `jumpedFrom`, the next-section rule, page jumps in a section (10 vs 11, page 54 to 87, a real emulator run with dropped reports), the 0.3 fallback, fast flipping (5 pages, 2 s, back and forth, dropped reports, Count as read after it), totals, JSON. |
| `test/reading/jump_confirmation_test.dart` | `loadTracker`, including books saved before the tracker existed, plus the dialog's text and answers. Closing the dialog counts as Keep reading. |
| `test/reading/passage_extractor_test.dart` | Never returns text past the boundary, for any input, plus edge cases. |
| `test/reader/reading_position_store_test.dart` | "the reading progress": kept across restarts next to `current`, leaves the position alone, null when missing or broken. Also: the old total is dropped, and a bad total reads as unknown. |
| `test/reader/readium_session_test.dart`, `test/reader/reader_position_test.dart` | Positions carry their section's page count once a full locator has given it. The page count is neither saved nor compared. |
| `test/home/book_screen_jump_test.dart` | The `BookScreen` wiring: asks once, the three answers, positions that come before the tracker loads, no ask on open, old books, a store that can't be opened, the Skipped ahead button (placement, narrow phones), flipping, the bar. |
| `test/story_map/story_map_boundary_test.dart` | Story Map and Ask stop at the boundary after a skip to another chapter or inside one. Also: Ask keeps the map up to the boundary after a skip, including a chapter whose last page is the boundary. Plus `pastBoundary` (not set for a book with no position yet), Count as read without reopening, no boundary saved, and rereading. |
| `test/home/ask_screen_test.dart` | "after a skip ahead not counted as read": the hint that says why there is nothing to ask, and Ask staying usable when the map reaches the boundary. |
