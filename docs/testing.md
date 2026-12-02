# Testing and Continuous Integration

This page says what we test, how to run it, and how bugs are tracked. It extends the test plan in
our living document (Process description → Test Plan & Bugs).

## Current status

Other pages link here for the test count and where the app has been tested, instead of
repeating them. When these change, update them here.

Checked on 2026-12-01, on `main` at `ee037e1`:

- **Unit and widget tests:** 1,930 pass and 6 are skipped
  (`flutter test --exclude-tags "live || benchmark"`). They cover 94.5% of `lib/`: see
  [Code coverage](#code-coverage).
- **Integration test, Android emulator** (weekly `acceptance.yml` run): last passed on
  2026-11-16. The runs on 2026-11-23 and 2026-11-30 failed; on 2026-11-30, 1 of its 4 tests
  failed.
- **Integration test, iPhone simulator** (weekly `ios.yml` run): last passed on 2026-11-09,
  4 of 4. On 2026-11-23, 1 of the 4 failed, and the runs on 2026-11-16 and 2026-11-30 hit the
  workflow's 45-minute limit. On the simulator the reader shows no progress percentage
  (issue #77).
- **Real phones:** real users tried the app on real Android phones in the user study. A real
  iPhone hasn't been tried yet.

## Test types

| Type | What it checks | Where | Runs in CI? |
| :--- | :--- | :--- | :--- |
| Unit tests | Plain Dart logic: reading position, large-jump rule, story model, passage extraction, search index, local storage, Ask's lookups and requests | `test/reading/`, `test/reader/`, `test/story_model/`, `test/search/`, `test/library/`, `test/notes/`, `test/ask/` | Yes |
| Widget tests | Screens in memory: library, API key, reader, notes, search sheet, Story Map, Ask | `test/home/`, `test/library/`, `test/settings/`, `test/story_map/`, `test/notes/` | Yes |
| Spoiler tests | Nothing past the reader is ever shown or sent (search, story model, text extraction, Ask) | `test/search/spoiler_property_test.dart`, `test/acceptance/story_model_spoiler_test.dart`, `test/ask/story_lookup_test.dart`, `test/ask/ask_engine_test.dart` | Yes |
| Edge-case tests | Odd EPUB markup, huge paragraphs, strange search queries | `test/corpus/edge_cases_test.dart` | Yes |
| **Integration test** | The whole app on a device: first launch, import, read, search, notes, API key, offline | `integration_test/app_test.dart` | Emulator workflow (Android), `ios.yml` (iPhone simulator) |
| Acceptance tests | 20 force-quits, offline reading, no unexpected network traffic | `tool/acceptance/`, [acceptance.md](acceptance.md) | Emulator workflow |
| Benchmarks | A 500,000-word book stays fast enough | `flutter test --tags benchmark`, [benchmarks.md](benchmarks.md) | No (manual) |
| Real-book corpus | 50 public-domain EPUBs and 24 broken variants | `flutter test --tags corpus`, [corpus-testing.md](corpus-testing.md) | No (needs the books) |
| Story Map updates | The Dart port matches the story model lab, and a failed update changes nothing | `flutter test test/story_update`, [story-update.md](story-update.md) | Yes |
| Manual | Usability sessions with outside readers | A user study on real Android phones; what it found is in [bug-log.md](bug-log.md) | No |

Tests use `flutter_test`, the test framework that ships with Flutter. It runs unit and widget
tests with one command, so there is nothing else to install. `integration_test` is also part of
the Flutter SDK.

## Run the tests

```bash
flutter pub get
flutter test --exclude-tags "live || benchmark"        # all unit and widget tests (CI does this)
flutter test test/reading/text_position_test.dart      # one file
flutter test --plain-name 'an earlier chapter'         # one test by name
flutter test integration_test -d <device id>           # integration test, needs an emulator
dart format lib test integration_test tool && flutter analyze
```

Start an emulator with `flutter emulators --launch <name>`, and find the device id with
`flutter devices`.

## Integration test

`integration_test/app_test.dart` runs the real app, with the real EPUB reader, on an Android
emulator or phone. It uses a generated 3-chapter book, so it needs no files or network.

Only three things are replaced: the file picker (returns the generated book), the key store
(kept in memory) and the API key check (answers by itself).

| Test | Steps and checks |
| :--- | :--- |
| Reader without an API key | First launch shows "Connect an AI provider". Skip it. Import the book. It opens in the reader. Next page moves the progress. Search finds a word from a read chapter, and finds nothing for a word in a chapter not reached yet. Notes is empty. Ask says "needs an API key". Story Map opens, but says to add a key before updating. Back in the library the book is "LAST OPENED". |
| Rejected API key | A key the check rejects keeps the reader on the key screen. |
| Valid API key | A valid key opens the library. After import, Ask opens, and Story Map shows its chapter slider. |
| Offline | The "You're offline" banner shows. Ask is locked, Story Map still opens. Going back online unlocks Ask. |
| Story Map files (by hand; system dialogs can't be automated) | Update a section, then pick **Export files…** from the ⋯ menu and save the zip to Files. It unzips to `store/` and `runs/`. **Load from file…** with that zip gives back a map that can still be updated. Loading a lone `story_model.json` shows the map, and says it can only be viewed. |

It cannot select text, so creating a highlight or note is covered by widget tests
(`test/home/read_screen_notes_test.dart`, `test/notes/`) instead. The generated book has no table
of contents, so Contents is covered by `test/reader/toc_builder_test.dart` and the real-book corpus.

It is not in the normal CI build, because it needs an emulator, which takes about 10 minutes to
start and build. It runs in the emulator workflow (see below), or by hand before a release.

## Add a new test

1. Create `test/<same folder as lib>/<name>_test.dart`. `flutter test` finds it by itself.
2. Import the code with `package:loremark/...`:

   ```dart
   import 'package:flutter_test/flutter_test.dart';
   import 'package:loremark/reading/text_position.dart';

   void main() {
     test('an earlier chapter is before a later one', () {
       expect(const TextPosition(1, 0.9) < const TextPosition(2, 0.1), isTrue);
     });
   }
   ```

   Use `testWidgets` for screens. Use a fake instead of a real service: see
   `test/home/fake_epub_reader_service.dart`.
3. Run the CI checks (above) and open a pull request. Each feature pull request includes tests for
   that feature.

## Continuous integration

We use **GitHub Actions**. The link to the repository is the file `.github/workflows/ci.yml`.
GitHub runs it on a fresh Ubuntu machine for every matching event, and shows the result as a check
on the commit and pull request.

Why GitHub Actions: our code, pull requests and bug issues are already on GitHub, it is free for
us, `subosito/flutter-action` installs the exact Flutter version, and it needs no other account.

What a build runs, using Flutter 3.47.7 (the version in `.metadata`):

1. `flutter pub get --enforce-lockfile`: fails if `pubspec.yaml` and `pubspec.lock` disagree.
2. `dart format --output=none --set-exit-if-changed .`: fails on unformatted code.
3. `flutter analyze`: fails on any error, warning or lint.
4. `flutter test --coverage --exclude-tags "live || benchmark"`: runs the tests and records
   coverage.
5. A coverage report is written to the job summary, and `lcov.info` is uploaded.

Any failing step makes the check red.

| Event | Runs CI? |
| :--- | :--- |
| Pull request opened, pushed to or reopened | Yes |
| Push or merge to `main` or `ui` | Yes |
| Manual run (Actions → CI → Run workflow) | Yes |
| Push to a branch with no pull request | No |

**Device workflows.** Two more workflows run the integration test on a simulated phone:
`.github/workflows/acceptance.yml` (Android emulator, plus the acceptance tests) and
`.github/workflows/ios.yml` (iPhone simulator). Each is slow (an emulator or simulator has to start and the app has to build), so they run by hand,
every Monday, and on pull requests labeled `device-tests`.

To make CI block merging, an admin turns on **Require status checks to pass** for `main` in
Settings → Branches and selects `Flutter (format, analyze, test)`.

## Code coverage

Coverage is the share of lines in `lib/` that run during the tests. It shows where no test
reaches. It does not show that a test checks the right thing.

```bash
flutter test --coverage --exclude-tags "live || benchmark"
dart run tool/coverage/report.dart
```

In CI, the same table is in the job summary and `coverage/lcov.info` is uploaded as an artifact.

Result on 2026-12-01 (1,930 tests): **94.5%** of lines in `lib/` ran (11,260 of 11,914), and
every file in `lib/` is loaded by at least one test.

| Folder | Lines covered | % |
| :--- | ---: | ---: |
| `lib/reading` | 148 of 148 | 100.0% |
| `lib/recap` | 33 of 33 | 100.0% |
| `lib/theme` | 57 of 57 | 100.0% |
| `lib/story_model` | 320 of 322 | 99.4% |
| `lib/search` | 1,181 of 1,218 | 97.0% |
| `lib/home` | 1,710 of 1,774 | 96.4% |
| `lib/story_map` | 1,811 of 1,893 | 95.7% |
| `lib/reader` | 890 of 936 | 95.1% |
| `lib/story_update` | 2,520 of 2,664 | 94.6% |
| `lib/notes` | 452 of 481 | 94.0% |
| `lib/ask` | 874 of 938 | 93.2% |
| `lib/settings` | 645 of 703 | 91.7% |
| `lib/library` | 328 of 368 | 89.1% |
| `lib/companion` | 274 of 342 | 80.1% |
| `lib/main.dart` | 17 of 37 | 45.9% |

The lowest are `main.dart` (the real keychain and file picker, which the tests replace) and
`lib/companion` (the animated companion in Ask).

## Bug tracking

Bugs are tracked in [GitHub Issues](https://github.com/bennyxzeng/Loremark/issues). The full list
with causes and fixes is in [bug-log.md](bug-log.md): 48 bugs so far: 38 fixed, 1 worked around, 2 fix in review and 7 open.

- **File an issue** with the "Bug report" form (`.github/ISSUE_TEMPLATE/bug_report.yml`). It asks
  for steps to reproduce, expected and actual result, and the build.
- **Priority label** (one per bug):
  - **P0**: spoiler leak, crash or lost data. Fix before any new feature.
  - **P1**: a feature gives wrong results or is hard to use.
  - **P2**: small or cosmetic.
- **Type label** (when it fits): `spoiler`, `crash`, `AI-quality`, `timeline`, `usability`,
  `test-harness`.
- **Title** starts with an ID: `BUG-nn` (app), `CI-nn` (tests and CI), `OPEN-nn` (not fixed yet).
- **Assign** the person who fixes it. When the fix is merged, close the issue with a comment
  naming the fix commit and pull request. A fix includes a test that fails without it.
- Add a row to [bug-log.md](bug-log.md).

## Not tested yet

- **Theories.** Deferred until after the beta.
- **The large-jump confirmation.** The rule is tested, but no screen asks the reader to confirm
  yet (issue #53).
- **Force-quit, offline and privacy checks on iOS.** They run on Android only.
