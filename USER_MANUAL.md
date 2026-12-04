# Loremark user guide

How to use Loremark, from getting a book to asking about the story. It's written for readers and
reviewers; how the features work inside the app is in [docs/](docs/).

Loremark is a reading companion for long books. Everything it shows stays within how far you've
read: search, the Story Map and Ask never use pages you haven't reached.

- [What you need](#what-you-need)
- [Get a book](#get-a-book)
- [Connect an AI provider](#connect-an-ai-provider)
- [Your library](#your-library)
- [Read](#read)
- [Notes](#notes)
- [Story Map](#story-map)
- [Ask](#ask)
- [Settings](#settings)
- [Offline](#offline)
- [When something goes wrong](#when-something-goes-wrong)

## What you need

- **A phone or emulator.** Loremark runs on Android 7 or later and iOS 15 or later. There's no
  ready-made download yet, so it's built from source: see
  [Getting started](README.md#getting-started) in the README. An Android emulator works on any
  computer; an iPhone or the iOS Simulator needs a Mac.
- **A DRM-free EPUB.** See [Get a book](#get-a-book).
- **An OpenAI, DeepSeek, or Gemini API key, for the AI features only.** Reading, highlights, notes, search
  and looking at a Story Map loaded from a file all work without one. See
  [Connect an AI provider](#connect-an-ai-provider).

## Get a book

Loremark opens **EPUB** files without DRM. Nothing comes with the app.

**Where to find free books**

- [Standard Ebooks](https://standardebooks.org/): carefully made public-domain books.
- [Project Gutenberg](https://www.gutenberg.org/): pick **EPUB3 (E-readers incl. Send-to-Kindle)**.

Books bought from Kindle, Apple Books or Google Play Books are DRM-protected and won't open.

**If your book is a PDF or another format,** convert it to EPUB first, for example with the free
[Calibre](https://calibre-ebook.com/) (**Convert books** → output format **EPUB**). How well this
works depends on the file: a PDF made from text converts reasonably, a scanned PDF has no text to
convert, and a page-for-page (fixed-layout) conversion keeps the original white pages.

**Put the file on your device**

- **Android emulator:** drag the `.epub` file from your computer onto the emulator window. It goes
  to **Downloads**.
- **Phone, or the iOS Simulator:** open the book's page in the device's browser and download it.
  It goes to **Downloads** on Android, or **Files → Downloads** on iOS.

**Import it:** in the library, tap **Import EPUB**. In the file picker, open the menu (☰) and choose
**Downloads**, then pick the file. The picker's **Recent** list is often empty for a file you just
copied over.

Your first book opens right away. Importing a file that's already in your library doesn't add a
second copy; Loremark says it's already there.

## Connect an AI provider

Ask and Story Map updates use your own **OpenAI**, **DeepSeek**, or **Gemini** API key. Requests go
straight from your phone to the provider. Usage depends on your provider's plan and quota.
With Gemini, Loremark uses the Interactions API with `store: false` and keeps Ask conversation history on your device.

**Get a key**

- **OpenAI or DeepSeek.** Create and copy a secret key, then add API credit to your account. OpenAI
  API billing is separate from ChatGPT Plus or Pro.
  [OpenAI API keys](https://platform.openai.com/api-keys) · [DeepSeek API keys](https://platform.deepseek.com/api_keys)
- **Gemini.** Choose **Create API key** in Google AI Studio, select or create a Google Cloud project,
  and copy the key. Gemini 4 Hydrogen has a free tier. Gemini 4 Neon requires a paid-tier project.
  [Google AI Studio](https://aistudio.google.com/apikey) · [Gemini model pricing](https://ai.google.dev/gemini-api/docs/pricing)

**Add it:** the first time you open Loremark, it asks for a key. Pick the provider, paste the key,
optionally give it a name, and tap **Save key**. Loremark checks the key with the provider before
saving it. If the provider is unreachable, **Save without checking** keeps the key so you can try it
later. The key is stored only on your device, in its secure storage.

You can tap **Skip for now** and add a key later in [Settings](#settings).

**Trying the AI features without paying for a key**

- **Look at a Story Map someone else built.** Viewing a map needs no key. If someone exports a map
  ([Story Map files](#story-map-files)) and sends it to you with the exact EPUB file they built it
  from, you can load it and explore the graph, characters and overview. It has to be the same file:
  a map built from another copy of the book, even the same edition, won't load.
- **Without a map or a key,** everything except Ask and Story Map updates still works.

## Your library

The library lists your books, with the last one you opened marked **LAST OPENED**. When you start
Loremark, it reopens the last book on the page where you left off.

- **Open a book:** tap it. The **‹** in the book's header goes back to the library.
- **Remove a book:** tap its **⋯** (Book options) → **Remove from library**. This deletes the book,
  its Story Map and its Ask conversations from the phone. Your notes and reading place are kept, so
  importing the same file again brings them back.
- **Settings:** the gear icon at the top of the library.

A book has four tabs at the bottom: **Read**, **Ask**, **Notes** and **Story Map**.

## Read

**Turning pages:** swipe, or use the **‹ ›** arrows at the bottom. The percentage is how far you
are through the whole book.

**Chapters:** the bar above the page shows the chapter you're in. The **≡** (Contents) button lists
the chapters; tap one to go there.

**Search:** the magnifying glass in the header searches the book, but only the part you've read.
Matches further on are never shown or counted. Tap a result to go to that passage. Put words in
quotes (`"glass harbor"`) to find them in that order.

**Highlights and notes**

1. Long-press a word to select it, then drag the handles to cover the passage you want.
2. Choose **Highlight**, **Add note** or **Copy**.
   - A **highlight** is always yellow.
   - A **note** gets a color (green, blue or pink) and an underline. Type your thought and tap
     **Save note**.
3. Tap a highlight or note on the page to read, edit or remove it. Adding a note to a highlight
   turns it into a note. If several notes cover the same words, Loremark asks which one you mean.

Notes stay on your phone and are never used as facts about the story.

**Skipping ahead.** Loremark keeps track of how far you've actually read, which is what the Story
Map, Ask and the recap use. If you jump well past it, with Contents, a search result, or more than
10 pages at once, it asks **You skipped ahead**:

- **Keep reading:** stay where you are, without counting what you skipped. Use this when you're
  only looking something up.
- **Go back:** return to where you were before the jump.
- **Count as read:** count everything up to here as read.

Flipping quickly through pages past where you'd read doesn't count them either. While you're ahead,
the progress bar at the bottom shows the gap, and a **SKIPPED AHEAD** button brings the same
choices back.

**Welcome back.** When you open a book that has a Story Map, Loremark offers a recap of where you
stopped: **Catch me up** opens [Ask](#ask) with a short recap of what you read last, and
**Keep reading** puts it away. It appears once per book each time you start the app, and only
online, with an API key and a Story Map that covers what you've read.

**The header** also shows:

- whether your page is in the Story Map: **IN MAP**, **NEEDS UPDATE** (you're past what it
  covers), **NOT IN MAP** or **NO MAP YET**. Tap it to open the Story Map.
- **UPDATING** and a timer while a Story Map update runs.
- an offline sign when there's no connection.

## Notes

The **Notes** tab lists the open book's notes and highlights by chapter.

- **All / Notes / Highlights** shows one kind or both.
- **Search notes**, the chapter picker and the color chips narrow the list.
- Tap a card to go to its passage in the Read tab.
- A card's **⋯** lets you **Edit** or **Delete** it.

## Story Map

The Story Map is a map of the book's characters, places and groups, and how they're connected. It
is built from the book with your API key, one section at a time, and it only ever shows what you've
read.

### Build the map

- **Update** adds the next section of the book to the map. Each section is one paid request and can
  take a few minutes, depending on its length, the model and the provider.
- **Choose** picks several sections to add in a row. **Select all main text** picks the story and
  leaves out front matter, illustrations and afterwords. Sections are always added in reading order,
  so skipping one leaves it out of the map for good; the list says what will be left out.
- For a new map, the first **Update** opens the same list, and the first section you pick is where
  the map starts.

While an update runs you can keep reading or switch tabs: the header shows **UPDATING** and the
time, and a banner tells you when it's done. **Update** becomes **Cancel**; when several sections
are queued, you can **Stop after this one**. If an update fails, the map stays as it was and the bar
says why; trying again is another paid request.

### Look at the map

The map has three views, and a **chapter slider** that sets the point in the story they show. Drag it
back to see the story as it stood at an earlier chapter. Dragging it past where you've read asks
first: **Show anyway** shows it.

- **Graph:** characters as circles, connected by their relationships. Pinch to zoom, drag to move
  around, and tap a circle to open that character's card. The **organization** and **location**
  chips add groups and places. The **?** button (Graph guide) explains the shapes and lines, and the
  full-screen button gives the graph the whole screen.
- **Characters:** everyone you've met, with a search box. Tap one for their card: what's known about
  them at the chosen chapter, grouped by kind, with links to the people and places it mentions.
- **Overview:** what you learned in the chosen chapter. The **Label guide** explains the labels on
  each fact.

### Story Map files

The **⋯** (Story Map files) button next to **Update** has:

- **Export files…** saves the map, and the record of every update, as a zip.
- **Load from file…** loads a map. A zip exported from Loremark can still be updated; a single
  `story_model.json` can only be viewed. It must have been built from the same EPUB file, and it
  replaces this book's current map.

## Ask

Ask is a chat about the book you're reading. It knows the page you're on and the few before it, and
looks up the rest in the Story Map, never past the end of your page. It needs an API key and a
connection.

- **Ask a question** in the box at the bottom. The answer appears as it's written. The stop button
  ends it early.
- **Citations:** the numbers in an answer point to the passages it comes from. Tap one to read the
  passage, and **Open in book** to go there. **Back to your page** returns you to where you were.
- **Conversations:** opening the book, or coming back to Ask after 5 minutes away, starts a new
  conversation. **New conversation** starts one yourself, and **Conversations** lists the saved ones
  to carry on or delete. They're kept on your phone.
- **Without a Story Map,** Ask can only use your recent pages, and says so. If you've skipped ahead,
  it asks you to go back or tap **Count as read** first.

Every question is paid for: one request, plus one for each round of lookups, at most 10.

## Settings

Open Settings with the gear icon in the library.

**AI provider: your keys.** You can save up to five keys.

- **Switch keys:** tap a key's row. The filled circle marks the key in use.
- **Rename or remove a key:** its **⋯** menu.
- **Add another key:** the button under the list.

While a Story Map update or an Ask answer is running, the key in use can't be switched or removed;
the circles are grayed out until it finishes.

**Story Map** and **Ask** each have their own **Model** and **Reasoning effort**. Higher effort can
give better results, but takes longer and costs more. A Gemini key offers **Gemini 4 Hydrogen**
(default) and **Gemini 4 Neon** for each feature. Both offer **Low**, **Medium**, **High** (default),
and **Extra high**.

**Strict quote check** (Story Map) rejects an
update when a quote can't be found in the book; it's off by default, since a rejected update has
still been paid for.

## Offline

Reading, highlights, notes, search and looking at a Story Map work without a connection. An
offline banner appears, and Ask and Story Map updates stay locked until you're back online.

## When something goes wrong

| What happens | What to do |
| :--- | :--- |
| The file picker's **Recent** list is empty | Open the menu (☰) → **Downloads**. |
| "That file isn't an EPUB Loremark can read" | Make sure it's a DRM-free `.epub`. Convert other formats first ([Get a book](#get-a-book)). |
| The key is rejected | Check that you copied the whole key from the selected provider and that your account or Gemini project has API access. |
| "Couldn't reach … to check the key" | Check your connection and try again, or tap **Save without checking**. |
| Ask or Story Map **Update** is locked | You're offline, or there's no API key: see [Settings](#settings). |
| A Story Map update failed | The map hasn't changed. The bar says why; try again, or try another model in Settings. Each try is a paid request. |
| "That Story Map was built from a different EPUB file" | A map only loads into the exact file it was built from. Get the EPUB from the same person as the map. |
| Ask says you skipped ahead | Go back, or tap **Count as read** if you've read that part. |
| The welcome back doesn't appear | It needs a Story Map that covers what you've read, an API key and a connection, and shows once per book each time the app starts. |
| Something else | [Open an issue](https://github.com/bennyxzeng/Loremark/issues) with what you did, the chapter you were on, and what you expected. Label any spoilers. |
