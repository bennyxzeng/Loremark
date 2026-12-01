import 'dart:io';

import 'package:flutter/material.dart';

import '../home/book_screen.dart';
import '../settings/settings_screen.dart';
import '../theme/decor.dart';
import '../theme/loremark_theme.dart';
import 'book.dart';
import 'book_repository.dart';

// OVERVIEW
// The app's home screen. It shows a header (wordmark + settings), a welcome
// banner with "Continue reading", and the list of imported books. It owns
// three user actions: open, import, and remove a book. All data comes from
// BookRepository. This screen only shows that data and calls repository
// methods.
//
// Widgets in this file:
//   LibraryScreen / _LibraryScreenState  stateful screen: loading, import,
//                                        navigation
//   _WelcomeBanner, _BannerBook          the gradient card at the top
//   _Wordmark                            the "L loremark." logo
//   _EmptyLibrary                        shown when there are no books yet
//   _BookTile                            one row in the book list
//   BookCover                            public, so other screens can reuse it

/// Asks the reader for an EPUB and returns its path, or null if they cancel.
// A typedef for a function type. The screen doesn't call a file picker
// plugin directly. main.dart passes in a real picker, and widget tests pass
// a fake `() async => 'test.epub'`. This is dependency injection, and it's
// what makes the import flow testable without a native file dialog.
typedef EpubPicker = Future<String?> Function();

/// The home screen: the reader's imported books and the way to add more.
///
/// On launch it resumes the last opened book; the book's header leads back
/// here.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.repository,
    required this.pickEpub,
  });

  // A *Future* of the repository, not the repository itself. Loading it
  // (reading the JSON index from disk) is async, and taking the Future lets
  // the screen render right away with "Opening your library…" instead of
  // waiting before runApp. Also injected for tests.
  final Future<BookRepository> repository;
  final EpubPicker pickEpub;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  // The screen has three loading states, read in build():
  //   _repository == null && _loadError == null  -> still loading
  //   _loadError != null                         -> loading failed
  //   _repository != null                        -> ready
  BookRepository? _repository;
  // Object? rather than Exception? because a Future can fail with anything.
  Object? _loadError;
  // True while an import is running. Disables both import buttons and
  // changes their label, so a double tap can't start two imports.
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    // initState can't be async, so we use .then() instead of await.
    widget.repository.then(
      (repository) {
        // `mounted` check: the Future may complete after this widget has
        // been disposed (e.g. a test ends quickly). Calling setState on an
        // unmounted State throws, so we stop here.
        if (!mounted) return;
        setState(() => _repository = repository);
        // Dart 3 "if-case" pattern: if lastOpened is non-null, bind it to
        // `book` and open it. This is the "on launch it resumes the last
        // opened book" behavior from the class doc.
        // _open isn't awaited (fire-and-forget). We don't need to wait for
        // the reader to close here.
        if (repository.lastOpened case final book?) _open(book);
      },
      onError: (Object error) {
        if (mounted) setState(() => _loadError = error);
      },
    );
  }

  Future<void> _open(Book book) async {
    // `!` is safe: _open is only reachable once _repository is set (from
    // initState after loading, or from taps that only appear when the list
    // is shown).
    // markOpened returns a Future (it saves to disk), but it isn't awaited.
    // The in-memory lastOpened updates synchronously, and the reader opens
    // without waiting for the file write.
    _repository!.markOpened(book);
    // push returns a Future that completes when the reader screen is popped
    // (the user goes back). So execution "pauses" here while they read.
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => BookScreen(book: book)));
    // On return, rebuild with an empty setState. Nothing in this State
    // changed, but repository data did (lastOpened, possibly reading
    // progress), and build() reads that data directly from the repository.
    if (mounted) setState(() {});
  }

  // Small helper that shows a snackbar message at the bottom of the screen.
  void _say(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _import() async {
    final repository = _repository!;
    final path = await widget.pickEpub();
    // null means the user cancelled the picker. The !mounted check is needed
    // because the picker is async and the screen could have gone away.
    if (path == null || !mounted) return;

    // Captured BEFORE importing. After the import the list is no longer
    // empty, so we couldn't tell whether this was the first book.
    final wasEmpty = repository.books.isEmpty;
    setState(() => _importing = true);
    try {
      // Record destructuring (Dart 3). importEpub returns the record
      // `({Book book, bool isNew})`, and `(:book, :isNew)` is shorthand for
      // `(book: book, isNew: isNew)`, creating two local variables.
      final (:book, :isNew) = await repository.importEpub(path);
      if (!mounted) return;
      // isNew == false means the repository recognised this EPUB as already
      // imported (a duplicate) and returned the existing Book.
      if (!isNew) {
        _say('“${book.title}” is already in your library.');
      } else if (wasEmpty) {
        // A first book goes straight to the reader.
        _open(book);
      }
      // (Otherwise it's a new book in a non-empty library. Nothing else to
      // do; the list shows it on the setState in `finally`.)
    } on FormatException {
      // Thrown by EpubPackage when the file isn't a zip, has no
      // container.xml/OPF, or the XML can't be parsed.
      _say('That file isn’t an EPUB Loremark can read.');
    } on FileSystemException {
      // Disk errors while copying the EPUB or writing the cover/index.
      _say('Couldn’t import that file.');
    } finally {
      // `finally` runs on success, on a caught error, AND after the early
      // `return` above, so the button can never stay stuck on
      // "Importing…".
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _remove(Book book) async {
    // showDialog returns whatever the dialog passes to Navigator.pop:
    // true for Remove, false for Cancel, and null if the user dismisses it
    // by tapping outside. That's why the check below is `!= true`, not
    // `== false`.
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove “${book.title}”?'),
        content: const Text(
          'The book is deleted from this device. '
          'The original file you imported is not affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // remove() deletes the book from the list and index, then deletes its
    // copied EPUB and cover files. The user's original file is untouched
    // (as the dialog says), because import made a copy.
    await _repository!.remove(book);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // Copied into a local variable so Dart's type promotion works: after the
    // `repository == null` check below, the compiler knows `repository` is
    // non-null. Fields like _repository don't get promoted, locals do.
    final repository = _repository;
    // Show an empty list while loading so the code below has one non-null
    // value to work with.
    final books = repository?.books ?? const <Book>[];

    return Scaffold(
      // The floating "Import EPUB" button only appears once there are books.
      // With an empty shelf, _EmptyLibrary shows its own big import button,
      // so we avoid showing two.
      // `onPressed: null` is Flutter's way of disabling a button.
      floatingActionButton: books.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _importing ? null : _import,
              backgroundColor: LoremarkColors.olive,
              foregroundColor: LoremarkColors.onOlive,
              icon: const Icon(Icons.add),
              label: Text(_importing ? 'Importing…' : 'Import EPUB'),
            ),
      // PaperBackground comes from theme/decor.dart (the textured paper
      // look). SafeArea keeps content clear of the notch and status bar.
      body: PaperBackground(
        child: SafeArea(
          // The whole page is one scrolling ListView, so the header and
          // banner scroll away with the books.
          child: ListView(
            // Bottom padding of 96 leaves room so the last book tile isn't
            // hidden behind the floating action button.
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 96),
            children: [
              Row(
                children: [
                  const _Wordmark(),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Settings',
                    onPressed: () => SettingsScreen.push(context),
                    icon: const Icon(
                      Icons.settings_outlined,
                      color: LoremarkColors.muted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _WelcomeBanner(
                lastOpened: repository?.lastOpened,
                // A method tear-off: passes the _open method itself as a
                // callback, the same as `(book) => _open(book)`.
                onContinue: _open,
              ),
              const SizedBox(height: 30),
              // kicker() and serif() are text-style helpers from
              // theme/loremark_theme.dart. "Kicker" is the small uppercase
              // label above a heading.
              Text('YOUR LIBRARY', style: kicker()),
              const SizedBox(height: 9),
              Text('Books', style: serif(29, height: 1.18)),
              const SizedBox(height: 20),
              // Collection-if/else-if/for inside a list literal. Exactly one
              // branch adds children: error, loading, empty, or the book
              // list. The `for` adds one _BookTile per book.
              if (_loadError != null)
                Text(
                  'Couldn’t open your library.\n$_loadError',
                  style: const TextStyle(color: LoremarkColors.muted),
                )
              else if (repository == null)
                const Text(
                  'Opening your library…',
                  style: TextStyle(color: LoremarkColors.muted),
                )
              else if (books.isEmpty)
                _EmptyLibrary(importing: _importing, onImport: _import)
              else
                for (final book in books)
                  _BookTile(
                    book: book,
                    // `repository` has no `?` here: in this else-branch the
                    // compiler has promoted it to non-null (see the comment
                    // at the top of build).
                    isLastOpened: book.id == repository.lastOpened?.id,
                    onOpen: () => _open(book),
                    onRemove: () => _remove(book),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The top of the library: a greeting over the companion illustration, and a
/// way back into the last book.
class _WelcomeBanner extends StatelessWidget {
  const _WelcomeBanner({required this.lastOpened, required this.onContinue});

  final Book? lastOpened;
  final void Function(Book) onContinue;

  // A Dart 3 switch *expression* with relational patterns. Cases are checked
  // top to bottom, so `< 12` here effectively means 5..11. `_` is the
  // default case. Taking `now` as a parameter (instead of calling
  // DateTime.now() inside) makes it easy to test.
  static String _greeting(DateTime now) => switch (now.hour) {
    < 5 => 'READING LATE',
    < 12 => 'GOOD MORNING',
    < 18 => 'GOOD AFTERNOON',
    _ => 'GOOD EVENING',
  };

  @override
  Widget build(BuildContext context) {
    // Local copy for null promotion (same reason as in build above).
    final book = lastOpened;
    return Container(
      height: 176,
      // Clips children (the illustration) to the rounded corners.
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: LoremarkColors.welcomeBorder),
        gradient: const LinearGradient(
          colors: [LoremarkColors.welcomeStart, LoremarkColors.welcomeEnd],
        ),
        boxShadow: [
          BoxShadow(
            color: LoremarkColors.readerTitle.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // The illustration fills the right side and fades out to the left,
          // under the text.
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            left: 150,
            // ShaderMask with BlendMode.dstIn keeps the image (dst) only where
            // the gradient (src) is opaque. The gradient goes from
            // transparent on the left to opaque white at 40% of the width,
            // so the image's left edge fades smoothly into the banner.
            // (The colour white doesn't matter, only its alpha does.)
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => const LinearGradient(
                colors: [Colors.transparent, Colors.white],
                stops: [0, 0.4],
              ).createShader(bounds),
              child: Image.asset(
                LoremarkArt.libraryHeader,
                fit: BoxFit.cover,
                // Alignment runs from (-1,-1) top-left to (1,1)
                // bottom-right. This shifts the crop slightly right and up
                // to frame the illustration.
                alignment: const Alignment(0.15, -0.35),
                // Decorative only: screen readers skip it.
                excludeFromSemantics: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_greeting(DateTime.now()), style: kicker(size: 9)),
                const SizedBox(height: 12),
                if (book != null)
                  _BannerBook(book: book)
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 170),
                    child: Text(
                      'Your shelf is waiting',
                      style: serif(
                        20,
                        height: 1.2,
                        color: LoremarkColors.welcomeTitle,
                      ),
                    ),
                  ),
                // Spacer pushes the "Continue reading" pill (or hint text) to
                // the bottom of the fixed-height banner.
                const Spacer(),
                if (book != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 190),
                    // Material + InkWell is the standard way to get a ripple
                    // on a custom-shaped button. customBorder clips the
                    // ripple to the same pill (stadium) shape.
                    child: Material(
                      color: LoremarkColors.paper.withValues(alpha: 0.92),
                      shape: const StadiumBorder(),
                      child: InkWell(
                        customBorder: const StadiumBorder(),
                        onTap: () => onContinue(book),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Flexible(
                                child: Text(
                                  'Continue reading',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: LoremarkColors.olive,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              const Icon(
                                Icons.chevron_right,
                                size: 18,
                                color: LoremarkColors.olive,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  const Text(
                    'Import an EPUB to begin.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: LoremarkColors.welcomeText,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The book in the banner: a small cover beside its title and author.
class _BannerBook extends StatelessWidget {
  const _BannerBook({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 165),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              boxShadow: [
                BoxShadow(
                  color: LoremarkColors.readerTitle.withValues(alpha: 0.18),
                  blurRadius: 6,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: BookCover(book: book, width: 38),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  book.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: serif(
                    16,
                    height: 1.25,
                    color: LoremarkColors.welcomeTitle,
                  ),
                ),
                // if-case + spread: if author is non-null, bind it to
                // `author` and insert BOTH widgets (spacer + text) with
                // `...[ ]`. A null author adds nothing, not even the gap.
                if (book.author case final author?) ...[
                  const SizedBox(height: 3),
                  Text(
                    author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: LoremarkColors.welcomeText,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// The logo: an olive "L" tile (its bottom-right corner is rounder, like a
// bookmark), then "loremark" and a gold ".".
class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 24,
          height: 30,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: LoremarkColors.olive,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(4),
              topRight: Radius.circular(4),
              bottomLeft: Radius.circular(4),
              bottomRight: Radius.circular(9),
            ),
          ),
          child: Text('L', style: serif(20, color: LoremarkColors.paper)),
        ),
        const SizedBox(width: 9),
        const Text(
          'loremark',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            letterSpacing: -1,
          ),
        ),
        const Text(
          '.',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            color: LoremarkColors.gold,
          ),
        ),
      ],
    );
  }
}

// The first-run state: illustration, explanation, and the primary import
// button. It receives `importing`/`onImport` from the parent State instead
// of owning that state, so both import buttons stay in sync.
class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({required this.importing, required this.onImport});

  final bool importing;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const SizedBox(height: 8),
        Image.asset(
          LoremarkArt.chibiReading,
          height: 170,
          excludeFromSemantics: true,
        ),
        const SizedBox(height: 10),
        Text('An empty shelf, for now', style: serif(19)),
        const SizedBox(height: 8),
        const Text(
          'Import a DRM-free EPUB to start reading.\n'
          'Books stay on this device.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            height: 1.6,
            color: LoremarkColors.muted,
          ),
        ),
        const SizedBox(height: 22),
        FilledButton.icon(
          onPressed: importing ? null : onImport,
          icon: const Icon(Icons.add),
          label: Text(importing ? 'Importing…' : 'Import EPUB'),
        ),
      ],
    );
  }
}

// One book in the list. Tapping the card opens it, and the ⋮ menu offers
// Remove. It is stateless: it only gets callbacks, and the parent State does
// the actual work (lifting state up).
class _BookTile extends StatelessWidget {
  const _BookTile({
    required this.book,
    required this.isLastOpened,
    required this.onOpen,
    required this.onRemove,
  });

  final Book book;
  final bool isLastOpened;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 4, 14),
          child: Row(
            children: [
              BookCover(book: book, width: 48),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (isLastOpened) ...[
                      Text('LAST OPENED', style: kicker(size: 9)),
                      const SizedBox(height: 5),
                    ],
                    Text(book.title, style: serif(17, height: 1.3)),
                    if (book.author case final author?) ...[
                      const SizedBox(height: 4),
                      Text(
                        author,
                        style: const TextStyle(
                          fontSize: 13,
                          color: LoremarkColors.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // <void> because the menu items don't return a value. Each item
              // runs its own onTap instead of going through the button's
              // onSelected.
              PopupMenuButton<void>(
                tooltip: 'Book options',
                icon: const Icon(Icons.more_vert, color: LoremarkColors.muted),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    onTap: onRemove,
                    child: const Text('Remove from library'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A book's cover, or its initial on a tinted card when it has none.
// Public (no underscore), unlike the other widgets here, so other screens
// can import and reuse it.
class BookCover extends StatelessWidget {
  const BookCover({super.key, required this.book, required this.width});

  final Book book;
  // Only the width is passed in. Height is derived (width * 1.45, roughly a
  // real book's proportions), so every cover has the same shape whatever
  // size it's drawn at.
  final double width;

  @override
  Widget build(BuildContext context) {
    // Built once and used in two places: when there's no cover, and as the
    // errorBuilder fallback when the cover file is missing or corrupt.
    final placeholder = ColoredBox(
      color: LoremarkColors.panel,
      child: Center(
        child: Text(
          // `.characters` (from package:characters, re-exported by Flutter)
          // splits by grapheme cluster, not UTF-16 code unit. So a title
          // starting with an emoji or accented letter gives the whole
          // character, where title[0] could give half of one.
          // Note: .first throws on an empty string. That's fine because the
          // title is never empty (it falls back to the file name, see
          // epub_metadata.dart).
          book.title.characters.first.toUpperCase(),
          style: serif(width * 0.45, color: LoremarkColors.gold),
        ),
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        width: width,
        height: width * 1.45,
        child: book.coverPath == null
            ? placeholder
            : Image.file(
                File(book.coverPath!),
                fit: BoxFit.cover,
                // If the file can't be loaded (deleted, corrupt), show the
                // placeholder instead of Flutter's error widget. `(_, _, _)`
                // uses Dart 3.7 wildcards: three ignored parameters
                // (context, error, stackTrace).
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}
