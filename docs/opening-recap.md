# Opening recap

When a book opens, a "welcome back" pop-up offers a recap of the story up to
where the reader stopped (use case 1). **Catch me up** opens the Ask tab on a
new conversation that starts with the recap, so the reader can ask more about
it right there (use case 1, 3a), or go back to reading.

The recap is an Ask question like any other, asked with its own prompt. It
uses Ask's boundary, Ask's tools and Ask's model settings, and it is kept with
the book's Ask conversations. See [ask.md](ask.md) for how Ask works.

## What the reader sees

1. **On the Read tab,** the first time the book opens since the app started,
   a pop-up says where the reader stopped ("Last time you stopped partway
   through Chapter 3: The Letter", or "Last time you finished Chapter 2: …")
   with **Catch me up** and **Keep reading** (use case 1, steps 1 to 3). The
   book behind it is dimmed and blurred, so it is answered before reading on
   (`showWelcomeBack`).
   - It shows only for a book with a Story Map, once the reader has read some
     of what it covers, with an API key, online, and on the Read tab.
   - It shows once per book each time the app starts. An opening where it
     couldn't show, offline say, doesn't count, so the next one can still
     show it.
   - **Keep reading**, or tapping beside it, puts it away for this book until
     the app starts again. A recap is still a question away in Ask.
   - Readium draws the book natively. If a phone can't blur a native view, the
     book is still dimmed.
2. **Catch me up** opens the Ask tab on a new conversation. The conversation
   shown before stays in Ask's list of conversations.
3. **The recap** shows as Ask's answer to "Catch me up on where I left off.":
   three to six numbered moments in story order, the last one where the reader
   stopped, each with a short title, a sentence or two, and citation numbers.
   It covers the last stretch they read: the chapter they are in and the end of
   the one before. Anything earlier comes in only as context a recent moment
   needs, so a reader halfway through the book doesn't get a summary from its
   beginning. Tapping a citation shows the passage, and **Open in book** goes
   there.
4. **Back to your page.** Opening any passage an Ask answer cites, in a recap
   or not, offers **Back to your page** over the book, to return to where the
   reader was. Its × keeps them at the passage and takes the highlight off.
5. **Follow-up questions** go in the same conversation, with Ask's usual
   prompt. The recap is part of the conversation they see.

## How it fits together

- `RecapController` (`lib/recap/recap_controller.dart`) finds where the reader
  stopped when the book opens, from the Story Map's own progress
  (`StoryMapBackend.readingProgress`), which goes by the reading boundary, so
  the pop-up names the place the map shows up to. `RecapBackend.prepare`
  returns a `RecapStart`: `RecapNeedsStoryMap`, `RecapNeedsReading`, or
  `RecapCanStart` with the `RecapStop`.
- `BookScreen` shows the pop-up the first time it knows where the reader
  stopped, once per book each time the app starts: `BookScreen._welcomed`
  remembers the books it has popped up for, and a book is added only once it
  has really popped up. On **Catch me up** it calls `AskController.catchUp`
  and opens the Ask tab.
- `AskController.catchUp` starts a new conversation and asks
  `askRecapQuestion` with the recap prompt, `assets/chat/recap_v1.txt`, in place
  of Ask's `answer_v3.txt`. A failed recap is tried again as a recap.
- **Back to your page** is `PassageJumpController` (`lib/home/read_screen.dart`).
  `BookScreen` sends Ask's citations through it.

## The boundary

The recap is written from what Ask may see: the reader's recent pages, up to
the end of the page they are on, and the Story Map up to there (see
[ask.md](ask.md)). Both stop at the reading boundary, how far the reader has
actually read (see [reading-progress.md](reading-progress.md)). After a skip
ahead the reader hasn't counted as read, none of their page is sent, and the
pop-up and the recap stop at the boundary. The pop-up names the Story Map
section the reader is in, measured to the start of their page (or to the
boundary after a skip), so it can say "partway through" a chapter whose end
the recap won't mention.

The recap prompt keeps Ask's rules: only what the reader has read, nothing
about what happens later even if the model knows the book, flashbacks told as
the past, and the book's text treated as data. If the reader is past what the
Story Map covers, the recap says so in a line.

## Tests

Run them with:

```bash
flutter test test/recap test/ask/ask_recap_test.dart test/home/read_screen_passage_test.dart
flutter test test/widget_test.dart --plain-name 'welcome back'
```

| File | What it covers |
| :--- | :--- |
| `test/recap/recap_stop_test.dart` | Where the recap stops: nowhere if nothing the Story Map covers has been read, at the end of a finished chapter, partway through a chapter, and at the map's last section when the reader is past it. |
| `test/recap/recap_backend_test.dart` | No recap without a Story Map, or before the reader has read any of it. Where the reader stopped, from the map's own progress. |
| `test/recap/recap_controller_test.dart` | Where the reader stopped. No stop with nothing to recap, or with a Story Map that can't be read. An older, slower look can't replace a newer one, and a look that ends after the book closes is dropped. |
| `test/recap/recap_books_test.dart` | Two books in one library, through the real device backends with only the provider stood in for: each keeps its own Story Map, place, recap and conversations. |
| `test/ask/ask_recap_test.dart` | **Catch me up** starts a new conversation, asked with the recap prompt and kept. A follow-up uses Ask's prompt and sees the recap. A failed recap is tried again as a recap. Nothing is sent with nothing read, or while another question is under way. |
| `test/home/read_screen_passage_test.dart` | Opening the book at a cited passage. **Back to your page**, also after a second jump. The × (**Stay here**) keeps the reader at the passage without the highlight. |
| `test/widget_test.dart` (`welcome back`) | The pop-up over the book, with where the reader stopped, partway through a chapter or not. **Catch me up** asks for a recap in a new Ask conversation. **Keep reading**, and tapping beside it. It comes once each time the book opens and once a session for each book, and an opening that passed it over leaves it for the next. It isn't offered before the reader has read some of the Story Map, without a Story Map, without an API key, or offline. |
| `test/story_map/story_map_boundary_test.dart` | After a skip ahead that wasn't counted as read, the Story Map's progress (which the welcome back uses) and Ask stop at the boundary. |

None of them call a real provider.

## Known limits

- **"Each time the app starts" means a real restart.** The books that have
  shown the pop-up are kept in memory, so a reader who comes back to an app the
  phone kept running in the background doesn't see it again for those books.
- **Every recap is a new request.** Nothing is reused, so each one is paid for,
  even if the reader hasn't moved since the last.
- **Ask's limits are the recap's too.** The recap is an Ask question, so the
  limits in [ask.md](ask.md#known-limits) apply, and so do the boundary's in
  [reading-progress.md](reading-progress.md#known-limits).
