<p align="center">
  <img src="docs/assets/loremark-hero.png" alt="Loremark — Your Story, Your Pace. Our reading companion and a sleeping calico cat in a sunlit library." width="100%">
</p>

<h1 align="center">Loremark</h1>

<p align="center">
  <strong>A reading companion that meets you where you are in the story.</strong><br>
  Remember the characters. Revisit your notes. Keep the mystery.
</p>

<p align="center">
  <a href="USER_MANUAL.md">User manual</a>
</p>

<p align="center">
  <a href="#what-works-in-the-final-release"><strong>What works in the final release</strong></a>
  &nbsp; · &nbsp;
  <a href="#getting-started">Getting started</a>
  &nbsp; · &nbsp;
  <a href="#how-it-works">How it works</a>
  &nbsp; · &nbsp;
  <a href="#the-story-model">The story model</a>
  &nbsp; · &nbsp;
  <a href="#ask-the-ai-chat">Ask</a>
  &nbsp; · &nbsp;
  <a href="#the-team">Team</a>
</p>

<p align="center"><sub>CSE 403 · Flutter app for Android and iOS · Final release</sub></p>

---

## Pick up the story, wherever you left it

Coming back to a long novel should feel like returning to a familiar world. But names fade, relationships get tangled, and a quick search can reveal the very twist you were hoping to discover yourself.

**Loremark is a reading companion for long, complex books.** It is one Flutter app for Android and iOS that brings EPUB reading, personal notes and highlights, and a spoiler-safe map of the story together around one principle: everything it shows should respect how far you have read.

Its central idea is a **versioned story model**: a record of what was known at each point in the book. Later chapters add to it without rewriting earlier snapshots, so you can look back at the story as you understood it then.

> **Your bookmark is a knowledge boundary.** A question at chapter 7 should be answered with information available through chapter 7.

## What works in the final release

These are the seven use cases that ship in the final release and where each one stands. The Theory tracker is now a [future plan](#future-plans).

| Use case | Status | What you can do today |
| :--- | :--- | :--- |
| **Get a recap when you come back** | **Operational** | When you open a book, a pop-up offers a recap up to where you stopped. **Catch me up** opens Ask on a new conversation that starts with the recap: numbered moments with citations to the book. Ask follow-up questions right there. **Keep reading** closes it until the app restarts. If you skipped ahead without counting it as read, the recap stops where you really stopped. Needs a Story Map and an API key. See [docs/opening-recap.md](docs/opening-recap.md). |
| **Take notes and highlights** | **Operational** | Select text in the reader and choose **Highlight**, **Add note** or **Copy**. Highlights are yellow, and notes can be green, blue or pink. They are drawn on the page and stay there as you turn pages. Tap one on the page to edit or remove it; if two cover the same words, Loremark asks which one you mean. Empty notes can't be saved, and deleting asks first. The Notes tab lists every note by chapter, with search, a color filter and an **All / Notes / Highlights** toggle. Tap a note to jump back to its passage. |
| **Look up a character** | **Operational** | A searchable list of the characters you have met, and a card for each one showing what is known as of the chosen chapter: description, relationships, events and first appearance. Opening a card by tapping a name in the reader isn't in yet. |
| **Explore the character graph** | **Operational** | A relationship graph of the characters, with a chapter slider. Move the slider back and facts from later chapters disappear, and relationship labels go back to how the book described them then. **Overview** lists what was new in the chapter selected by the slider. Tap a character to open their card. Updates can take a few minutes per section. You can keep reading while they run. |
| **Ask about the story** | **Operational** | Ask a question in the Ask tab. The AI sees the page you are on and the few before it, and looks the rest up in the Story Map, up to the end of that page and no further. If the answer isn't known yet at your point in the story, it says so. Answers stream in and cite the paragraphs they come from: tap a number to read it, then **Open in book** to go there. Pick Ask's model and effort in Settings, apart from Story Map updates. See [docs/ask.md](docs/ask.md). |
| **Connect your own AI key** | **Operational** | On first launch, connect an OpenAI or DeepSeek API key. Loremark checks the key with the provider and keeps it in the phone's secure storage. In Settings you can save up to five keys, name them, and switch between them; the key in use can't be switched or removed while a Story Map update or an Ask answer is running on it. **Skip for now** still lets you read and take notes, with Ask and the Story Map locked until you add a key. |
| **Search what you've read** | **Operational** | Tap Search in the Read tab. The sheet shows how far it searches ("Searching what you've read, through Chapter 7"). Results are grouped by chapter, best match first, with the matched words marked. Part of a word matches longer words, and quotes match an exact phrase. Matches later in the book are never shown or hinted at. Tap a result to jump there with the passage highlighted. The first search builds an index that is saved on the phone. |

These features support the use cases above, and all of them work in the final release:

- **Library and reader.** Import DRM-free EPUBs, read them with [Readium](https://readium.org/), jump to a chapter from the contents, and reopen each book on the page where you left off.
- **Skip-ahead protection.** Loremark tracks how far you've actually read. If you jump to a later chapter or skip more than 10 pages at once, it asks whether to count the skipped part as read. If you flip through pages too fast to read them, they're not counted. A bar under the reader shows the gap, and **Skipped ahead** lets you go back or count it as read.
- **Offline mode.** Reading, notes and search work without a connection. An offline banner appears, and features that need the network stay locked until you are back online.

### Walkthrough: one use case through every part of Loremark

Taking notes and highlights, with the setup it needs, runs through every major part of the app: the AI provider connection, the library, the Readium reader, on-device storage and the Notes tab. Follow these steps on a fresh install:

1. **Connect an AI provider.** Enter an OpenAI or DeepSeek API key. Loremark calls the provider to check it, rejects a key that doesn't work, and saves one that does.
2. **Import a book.** In the library, tap **Import EPUB** and pick a DRM-free EPUB. Loremark copies it into the app's storage and adds it to your library.
3. **Read.** Open the book. Turn pages by swiping or with the arrows, and use the contents button to jump to a chapter.
4. **Highlight and add a note.** Long-press to select a sentence and tap **Highlight**. Select another passage, tap **Add note**, type a thought and save it.
5. **Check that it stays.** Turn the page and come back, then close and reopen the app. The book opens on the same page with your highlight still drawn.
6. **Find it again.** Open the **Notes** tab. Switch between **All**, **Notes** and **Highlights**, then tap your note to jump back to the passage in the Read tab.
7. **Explore the story.** Open the **Story Map** tab, look at the graph and a character card, and drag the chapter slider back to see an earlier point in the story.

## How it works

```mermaid
flowchart TB
    subgraph READ["Reading"]
        direction LR
        IMP[Import EPUB] --> LIB[(Library)] --> RDR[Readium reader]
        RDR --> POS[(Reading position)]
        RDR -->|select text| NOTES[(Notes and highlights)]
        POS -->|cutoff| SRCH[Search what you've read]
        POS --> TRK[Progress tracker]
        NOTES --> NTAB[Notes tab]
        NTAB -->|tap a note| RDR
    end
    subgraph AI["AI requests"]
        KEY[Your AI key] -->|checked| SEC[(Secure storage)] --> LOCK[AI lock + offline banner]
        RECAP[Opening recap] -->|Catch me up| ASK[Ask tab]
        ASK --> COORD[AI request coordinator]
        CTX[Context: passages before the boundary + story facts] -->|context| COORD
        COORD -->|request| API[API management]
    end
    subgraph MAP["Story Map"]
        direction LR
        SM[(Versioned story model)] --> SNAP[Snapshot at the chosen chapter] --> CARDS[Graph and character cards]
    end
    READ ~~~ KEY & RECAP & CTX
    COORD -->|validated new revision| MAP
    MAP -->|Update| COORD
    API <-->|HTTPS + your key| LLM[External LLM provider: OpenAI or DeepSeek]

    classDef reading fill:#fed9a0,stroke:#b8862f,color:#2b2116;
    classDef ai fill:#b9d9f9,stroke:#3d6e99,color:#14273a;
    classDef story fill:#b7ebb5,stroke:#467a4a,color:#16301a;
    classDef provider fill:#e0cff9,stroke:#7c5aa8,color:#2a1a40;
    class IMP,LIB,RDR,POS,NOTES,SRCH,TRK,NTAB reading;
    class KEY,SEC,LOCK,RECAP,ASK,COORD,CTX,API ai;
    class SM,SNAP,CARDS story;
    class LLM provider;
    style READ fill:#fff4e5,stroke:#b8862f,color:#9a5f12
    style AI fill:#eef5fe,stroke:#3d6e99,color:#264d70
    style MAP fill:#eef8ec,stroke:#467a4a,color:#2f5e33
```


| Part | What we use |
| :--- | :--- |
| **App** | Flutter 3.47.7 and Dart: one codebase for Android and iOS. |
| **Book rendering** | Readium, through the [`flutter_readium`](https://pub.dev/packages/flutter_readium) 0.8.0 plugin, with one fix so its page script runs on iOS (`third_party/flutter_readium`). |
| **On-device storage** | JSON files in the app's private folder: the library, reading positions, each book's notes, and search indexes. |
| **AI provider** | OpenAI or DeepSeek, called straight from the app with the reader's own key. The key is kept with `flutter_secure_storage`. There is no Loremark server. |
| **[Story model](#the-story-model)** | Versioned JSON of characters, relationships and events, each linked to the chapter it comes from. The app shows the snapshot for the chosen chapter. |
| **Connectivity** | `connectivity_plus` drives the offline banner and locks features that need the network. |

### Spoiler and privacy rules

- **Only what you've read.** Search covers the book only up to your furthest page. The Story Map shows the chapter you choose and hides facts from later ones. The Story Map, the recap and Ask stop at how far you've actually read, so pages you skipped don't count until you say so.
- **Earlier snapshots don't change.** A later reveal adds a new snapshot instead of rewriting an earlier one.
- **Your notes stay yours.** Notes and highlights are stored on the phone and are never used as facts about the story.
- **Reading works offline.** The book, your place in it and your notes are all on the device.
- **Your books stay on the phone.** Requests go only to your AI provider: the API key check, Story Map updates you start, and questions you ask in Ask, which carry the page you are on, the conversation so far, and the parts of the Story Map the AI looks up. [docs/acceptance.md](docs/acceptance.md) describes the privacy audit.

## Future Plans

- A Theory tracker that checks your guesses as the story reveals more.
- Confusion detection that notices rereading and stalls and offers a nudge
- An AI-generated map of the story's world, and, if time allows, training our own model.

## Testing

- **Unit and widget tests.** Every pull request runs them with `dart format` and `flutter analyze` on GitHub Actions. The current count and coverage are in [docs/testing.md](docs/testing.md#current-status).
- **Start-to-finish test.** `integration_test/app_test.dart` runs the real app on an Android emulator or iPhone simulator: first launch, API key, import, read, search, notes and offline mode. It follows the walkthrough above, except for creating a highlight, which needs native text selection and is covered by widget tests. It runs every week on both in CI; its latest results are in [docs/testing.md](docs/testing.md#current-status).
- **Acceptance checks.** 20 force-quit trials for restoring your place, an offline trial and a privacy audit run on an Android emulator. See [docs/acceptance.md](docs/acceptance.md).
- **Spoiler safety.** Tests check that search, the story model and Ask never show or send text or facts from later chapters (`test/search/spoiler_property_test.dart`, `test/acceptance/story_model_spoiler_test.dart`, `test/ask/story_lookup_test.dart`, `test/ask/ask_engine_test.dart`).
- **Scale and real books.** See [docs/benchmarks.md](docs/benchmarks.md) and [docs/corpus-testing.md](docs/corpus-testing.md).
- **Bug tracking.** Bugs are GitHub issues with a P0, P1 or P2 label. There are 48 so far, listed with causes and fixes in [docs/bug-log.md](docs/bug-log.md).

## Getting started

[![CI](https://github.com/bennyxzeng/Loremark/actions/workflows/ci.yml/badge.svg)](https://github.com/bennyxzeng/Loremark/actions/workflows/ci.yml)

To set up the app and run the same checks as CI (requires [Flutter 3.47.7](https://docs.flutter.dev/get-started)):

```bash
git clone https://github.com/bennyxzeng/Loremark.git
cd Loremark
flutter pub get
dart format .
flutter analyze
flutter test --exclude-tags "live || benchmark"
```

The start-to-finish test needs a connected emulator, simulator or phone. List devices with `flutter devices`, then run:

```bash
flutter test integration_test -d <device id>
```

### Run the app

The reader uses Readium, so it needs a real device or emulator. `flutter test` uses a fake reader instead. With an Android phone or emulator connected (Android SDK with platform 37):

```bash
flutter run
```

Then follow the [walkthrough](#walkthrough-one-use-case-through-every-part-of-loremark). Any DRM-free EPUB works for reading and notes, for example one from [Project Gutenberg](https://www.gutenberg.org/). iOS builds from the same code and needs iOS 15 or later; where each platform has been tested is in [docs/testing.md](docs/testing.md#current-status). See [docs/epub-reader.md](docs/epub-reader.md) for how the reader works and for Mac and iOS steps.

### Repository structure

```text
Loremark/
├── lib/                    App code, one folder per feature. main.dart starts the app.
│   ├── home/               Book screen with the Read, Notes and Ask tabs
│   ├── library/            Library screen, EPUB import, book metadata
│   ├── reader/             Readium reader, table of contents, saved reading position
│   ├── reading/            How far you have read, pulling passages out of the book
│   ├── notes/              Notes and highlights: data, storage, the note list
│   ├── search/             Spoiler-safe search index and the search sheet
│   ├── story_model/        Versioned story model and chapter snapshots
│   ├── story_update/       Building and updating the Story Map with the AI provider
│   ├── story_map/          Story Map tab: graph, character cards, chapter overview
│   ├── ask/                Ask: the AI chat, its reading boundary and citations
│   ├── recap/              The opening recap offered when you return to a book
│   ├── companion/          The animated reading companion shown in Ask
│   ├── settings/           Settings, API keys, the AI activity lock
│   └── theme/              Colors, text styles, decoration
├── test/                   Unit and widget tests, mirroring lib/ (see docs/testing.md)
│   ├── acceptance/         Acceptance tool tests and the story model spoiler test
│   ├── corpus/             Tests against real books
│   ├── fixtures/           Sample Story Map data used by tests
│   └── support/            A synthetic book shared by tests
├── integration_test/       Start-to-finish test that runs the real app on a device
├── assets/
│   ├── story_update/       Prompt and schema for Story Map updates
│   ├── chat/               Prompts for Ask and the recap
│   ├── app/                Companion illustrations used in the app
│   ├── companion/          Animated companion sprites
│   ├── reader/             The reader's page script
│   ├── images/             Full-size source art
│   └── ai_chat_illust/     Source layers for the companion sprites
├── tool/                   Scripts outside the app: acceptance trials, benchmarks, coverage
├── docs/                   Feature guides, test reports, the bug log
├── third_party/
│   └── flutter_readium/    flutter_readium 0.8.0 with our iOS fix (see LOREMARK.md)
└── android/, ios/          Platform projects generated by Flutter
```

A new feature gets its own folder under `lib/`, with its tests in the matching folder under `test/`. Its tab or screen goes in `home/` if it belongs to the book screen.

Have feedback? [Open an issue](https://github.com/bennyxzeng/Loremark/issues) with the reading scenario, the chapter you were on, and what you expected Loremark to do. Clearly label any spoilers in examples.

## The story model

A diagram of the story model at a glance, and every field and label explained, are in [Story Model: file structure and labels](docs/story-model-format.md), in English and Chinese.

### Build a Story Map with an AI assistant

The experimental [LAMS V5 CLI](tool/story_v5/README.md) builds a separate series archive from EPUB chapters and can show a character's history up to a reading position. The phone app and the instructions below use the existing 2.x formats. For historical V3 or V4 runs, see [archived workflows](tool/story_v5/README.md#旧版归档).

Choose one of two skills in this checkout. Both use the [offline Dart CLI](tool/story_update/README.md) for export, validation and packaging. The assistant reading the book may process text remotely and use your plan allowance.

| Skill | When to use it |
| --- | --- |
| [`$loremark-analyze`](skills/loremark-analyze/SKILL.md) | Read chapters in the current chat, delegating each chapter to a fresh reader when supported. This is the default for ordinary analysis, progress checks and packaging. |
| [`$loremark-batch`](skills/loremark-batch/SKILL.md) | Run a [serial CLI batch or single-chapter comparison](tool/story_update/README.md#cli-批处理) with Claude Code, Codex or Antigravity. Check the selected service and plan allowance before sending chapter text and history. |

If your client has the skills installed, invoke them by name. Otherwise, open the checkout in your assistant and give it the path to the appropriate skill. For example, to use the current chat, try this prompt with your EPUB path.

> Read `skills/loremark-analyze/SKILL.md` and follow it to analyze the main text of `my-book.epub`. Resume existing progress and create a verified Story Map ZIP.

Resume with the original skill and work directory. Load the ZIP from **Story Map → ⋯ → Load from file…** with the same EPUB. Series stores with inherited history are currently CLI-only.

## Ask: the AI chat

How Ask works, from a diagram at a glance down to each request it sends, is in [Ask: how the AI chat works](docs/ask.md), in English and Chinese.

## Meet your reading companion

<p align="center">
  <strong>✦ Loremark ✦</strong><br>
  <em>The bookmark spirit who reads beside you.</em>
</p>

<table>
  <tr>
    <td width="38%" valign="middle" align="center">
      <img src="docs/assets/loremark-companion-front-view-v2.png" alt="Full-body front view of Loremark with long ash-brown hair, green ribbons, a cream blouse, gold-embroidered dark cloak, pleated skirt, and slim-soled black boots." width="100%">
    </td>
    <td width="62%" valign="middle">
      <h3>Character profile</h3>
      <p><strong>Name</strong> · Loremark<br>
      <strong>Role</strong> · Your spoiler-free reading companion<br>
      <strong>Personality</strong> · Gentle, clever, curious, and attentive</p>
      <p><strong>Loves</strong><br>
      Good stories, the notes in your margins, untangling character relationships, and thinking through a theory together.</p>
      <p><strong>Signature look</strong><br>
      Ash-brown hair, amber eyes, forest-green ribbons, a gold star brooch, and an embroidered cloak.</p>
      <p><strong>Her promise</strong><br>
      <em>“I only see as far as you’ve read.”</em></p>
    </td>
  </tr>
</table>

Think of her as the little spirit tucked between your pages: ready with a reminder when a name slips your mind, curious about the theory you scribbled down, and happy to wait while you discover the next chapter yourself. Her warmth, bookish curiosity, and gentle promise come from the original character design.

<p align="center"><strong>✧ Little moments between chapters ✧</strong></p>

<table width="100%">
  <tr>
    <td colspan="3" align="center">
      <img src="docs/assets/loremark-chibi-moments-v2.png" alt="Three tiny, big-headed chibi Loremark mascots: happily reading with a cat, pondering a theory in round glasses, and winking with a no-spoilers hush gesture." width="100%">
    </td>
  </tr>
  <tr>
    <th align="center" width="33%">One more page</th>
    <th align="center" width="34%">Wait… a theory!</th>
    <th align="center" width="33%">Shh… no spoilers</th>
  </tr>
  <tr>
    <td align="center" valign="top"><sub>A good book. A sleepy cat.<br>No hurry.</sub></td>
    <td align="center" valign="top"><sub>Glasses on.<br>Let’s look at the clues.</sub></td>
    <td align="center" valign="top"><sub>The next discovery<br>belongs to you.</sub></td>
  </tr>
</table>

<p align="center">
  <em>“Let’s pause here, and remember all the good things that have happened.”</em><br>
  <sub>— Loremark · adapted from the original character sheet</sub>
</p>

<details>
<summary><strong>View the original character design sheet</strong></summary>

<br>

<img src="docs/assets/loremark-character-sheet.png" alt="Original Loremark mascot reference with portraits, expressions, outfit details, a color palette, and reading scenes." width="100%">

</details>

<sub>The character sheet was supplied by the project team. The banner, front-view character illustration, and chibi illustrations are AI-generated from that reference. See the <a href="docs/assets/README.md">asset notes and generation prompts</a>.</sub>

## The team

Built as a **CSE 403** team project.

| Team member | Role |
| :--- | :--- |
| **Boheng (Frank) Hao** | Full-stack Development |
| **Vitalii Khlivetskyy** | Product Management, System Design, Backend Development |
| **Mark Kolivoshka** | Full-stack Development|
| **Khanh (Kevin) Pham** | Full-stack Development, Infrastructure |
| **Gregory Romashchenko** | Backend Development, System Design |
| **Benjamin Zeng** | Project Management, Backend Development |

---

<p align="center">
  <strong>Your Story, Your Pace.</strong><br>
  <sub>Same story. Deeper understanding.</sub>
</p>
