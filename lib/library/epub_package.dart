import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

// OVERVIEW
// An EPUB is a ZIP file of XHTML, CSS, and images, plus some XML that
// describes the book. This file is the single shared EPUB parser: it unzips
// the file and parses that XML. epub_metadata.dart (library),
// reader/epub_sections.dart (reader), and story_update/story_book.dart all
// build on it, so the EPUB rules live in one place.
//
// How an EPUB is laid out:
//   META-INF/container.xml   says where the package document (.opf) is
//   OEBPS/content.opf        the "package document", which has:
//       <metadata>  title, author, ...      (read by epub_metadata.dart)
//       <manifest>  every file in the book: <item id href media-type>
//       <spine>     reading order: <itemref idref="..."> pointing at
//                   manifest ids
//
// The flow is: zip -> container.xml -> OPF path -> OPF -> manifest + spine.

/// One `item` of the package manifest.
// For example: <item id="ch1" href="text/ch1.xhtml"
//               media-type="application/xhtml+xml"/>
class EpubManifestItem {
  const EpubManifestItem({
    required this.id,
    required this.href,
    required this.path,
    required this.mediaType,
    required this.properties,
  });

  final String id;

  /// The `href` as written, relative to the package document.
  final String href;

  /// [href] resolved to a path inside the archive.
  // Both are kept because they mean different things. href is relative to
  // the OPF's folder ("text/ch1.xhtml"). path is what archive.findFile()
  // needs ("OEBPS/text/ch1.xhtml"). Mixing them up is a common source of
  // "file not found" bugs.
  final String path;
  final String? mediaType;

  /// The space-separated `properties`, such as `cover-image`.
  // Stored as a Set: a fast `contains` check, and duplicates don't matter.
  // Other values include "nav" (the EPUB 3 table of contents) and "svg".
  final Set<String> properties;
}

/// One `itemref` of the package spine.
// For example: <itemref idref="ch1"/> or <itemref idref="notes" linear="no"/>
class EpubSpineRef {
  const EpubSpineRef({required this.idref, required this.linear});

  /// The id of the manifest item. A broken EPUB may name an id that is not in
  /// the manifest.
  // That's why callers write `package.manifest[ref.idref]?.path`: the map
  // lookup can return null, and they must handle it.
  final String idref;

  /// False for `linear="no"`.
  // linear="no" marks content outside the main reading flow (footnotes,
  // answer keys, pop-ups). The spine keeps these items; callers decide
  // whether to skip them.
  final bool linear;
}

/// The package document of an EPUB, found through `META-INF/container.xml`.
///
/// Everything that reads an EPUB goes through this, so there is one parser.
class EpubPackage {
  // A private named constructor (`EpubPackage._`). Outside code can't call
  // it, so the only way to get an EpubPackage is through the factories
  // below. Every instance is therefore fully parsed and valid.
  EpubPackage._({
    required this.archive,
    required this.opfPath,
    required this.opf,
    required this.manifest,
    required this.spine,
  });

  /// Unzips [bytes] and reads the package document.
  ///
  /// Throws a [FormatException] if [bytes] is not an EPUB.
  // A `factory` constructor can run logic (and throw) before returning an
  // instance. A normal generative constructor can't do that as easily.
  factory EpubPackage.fromBytes(Uint8List bytes) {
    // `final Archive archive;` with no value yet: Dart's definite-assignment
    // analysis lets us assign it once inside the try. If decoding fails we
    // throw, so it is never read unassigned.
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on Object {
      // `on Object` catches anything thrown, Errors as well as Exceptions,
      // because the zip library can throw various types on garbage input.
      // They are all turned into one FormatException, so callers only need
      // to catch one type (library_screen does `on FormatException`).
      throw const FormatException('Not a zip archive');
    }
    return EpubPackage.fromArchive(archive);
  }

  /// Throws a [FormatException] if [archive] is not an EPUB.
  // Split from fromBytes so code that already has an unzipped Archive can
  // skip decoding again.
  factory EpubPackage.fromArchive(Archive archive) {
    // Step 1: container.xml always has this fixed path. It's the one file
    // whose location the EPUB spec fixes.
    final container = _parseXml(archive, 'META-INF/container.xml');
    // Step 2: <rootfile full-path="OEBPS/content.opf" .../> says where the
    // OPF is. "full-path" means relative to the zip root. An EPUB can list
    // several renditions; we take the first.
    final opfPath = container
        .findAllElements('rootfile', namespaceUri: '*')
        .firstOrNull
        ?.getAttribute('full-path');
    if (opfPath == null) throw const FormatException('No package document');
    final opf = _parseXml(archive, opfPath);

    // Step 3: build the manifest map, id -> item.
    final manifest = <String, EpubManifestItem>{};
    for (final item in opf.findAllElements('item', namespaceUri: '*')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      // Skip malformed items instead of failing the whole book.
      if (id == null || href == null) continue;
      // putIfAbsent: if an id appears twice (an invalid but real-world
      // case), the FIRST one is kept. Plain `manifest[id] = ...` would keep
      // the last. The `() => ...` closure only runs when the key is new.
      manifest.putIfAbsent(
        id,
        () => EpubManifestItem(
          id: id,
          href: href,
          path: _resolve(opfPath, href),
          mediaType: item.getAttribute('media-type'),
          // "cover-image  svg" -> {"cover-image", "svg"}. The .where drops
          // the empty strings that split() produces for doubled spaces or an
          // empty attribute.
          properties: (item.getAttribute('properties') ?? '')
              .split(' ')
              .where((property) => property.isNotEmpty)
              .toSet(),
        ),
      );
    }

    // Step 4: the spine, in reading order. This is a list literal with a
    // `for` inside it (collection-for), Dart's equivalent of a list
    // comprehension.
    final spine = [
      for (final itemref in opf.findAllElements('itemref', namespaceUri: '*'))
        EpubSpineRef(
          // A missing idref becomes '' instead of the item being dropped, so
          // spine indexes still match the real document order. Looking up ''
          // in the manifest just returns null.
          idref: itemref.getAttribute('idref') ?? '',
          // linear defaults to true. Only an explicit "no" (any case, any
          // surrounding whitespace) makes it false. If the attribute is
          // missing, null != 'no' is true.
          linear: itemref.getAttribute('linear')?.trim().toLowerCase() != 'no',
        ),
    ];

    return EpubPackage._(
      archive: archive,
      opfPath: opfPath,
      opf: opf,
      manifest: manifest,
      spine: spine,
    );
  }

  // The unzipped files. Kept so callers can read chapter XHTML or images
  // later with archive.findFile(path).
  final Archive archive;
  // e.g. "OEBPS/content.opf". Needed to resolve relative hrefs.
  final String opfPath;
  // The parsed OPF XML, exposed so callers (epub_metadata) can query
  // <metadata> directly.
  final XmlDocument opf;

  /// The manifest items by id. The first wins if an id is repeated.
  final Map<String, EpubManifestItem> manifest;

  /// Every `itemref` in spine order, including non-linear ones.
  final List<EpubSpineRef> spine;

  /// Resolves [href], relative to the package document, to a path inside the
  /// archive.
  // A public wrapper around the private _resolve, with this package's
  // opfPath filled in.
  String resolve(String href) => _resolve(opfPath, href);
}

/// Percent-decodes [path] the way manifests and renderers write it, leaving
/// it as is when it is not valid percent-encoding.
// hrefs are URLs, so "My%20Chapter.xhtml" means the zip entry
// "My Chapter.xhtml". Uri.decodeFull throws ArgumentError on bad input such
// as a lone "%" ("100%.xhtml"). In that case we assume the path wasn't
// encoded and return it unchanged. It's public because the reader and
// story_book code decode paths the same way.
String decodeEpubPath(String path) {
  try {
    return Uri.decodeFull(path);
  } on ArgumentError {
    return path;
  }
}

// Finds a file in the zip and parses it as XML, turning every failure into a
// FormatException (same reason as in fromBytes: one exception type for
// callers to catch).
XmlDocument _parseXml(Archive archive, String path) {
  final file = archive.findFile(path);
  if (file == null) throw FormatException('Missing $path');
  try {
    // allowMalformed: true replaces invalid UTF-8 bytes with U+FFFD (�)
    // instead of throwing. Some real EPUBs have small encoding errors, and
    // we'd rather show a stray character than reject the book.
    return XmlDocument.parse(utf8.decode(file.content, allowMalformed: true));
  } on XmlException {
    throw FormatException('Unreadable $path');
  }
}

// Joins an href onto the OPF's folder and normalizes the result into a clean
// zip path. Examples with opfPath = "OEBPS/content.opf":
//   "text/ch1.xhtml"       -> "OEBPS/text/ch1.xhtml"
//   "../images/cover.jpg"  -> "images/cover.jpg"   (.. pops a folder)
//   "./a//b.xhtml"         -> "OEBPS/a/b.xhtml"    (. and empty parts dropped)
//   "Ch%201.xhtml"         -> "OEBPS/Ch 1.xhtml"   (percent-decoded)
// Zip entries never start with "/" and never contain "." or "..", so the
// path has to be in this form for archive.findFile to match.
String _resolve(String opfPath, String href) {
  // base = the OPF's folder with a trailing slash ("OEBPS/"), or '' when the
  // OPF is at the zip root ("content.opf").
  final base = opfPath.contains('/')
      ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
      : '';
  // `parts` works as a stack of path segments.
  final parts = <String>[];
  for (final part in decodeEpubPath('$base$href').split('/')) {
    if (part == '..') {
      // Go up one folder. The isNotEmpty guard means a ".." past the root
      // is ignored instead of crashing (it can't escape the zip).
      if (parts.isNotEmpty) parts.removeLast();
    } else if (part != '.' && part.isNotEmpty) {
      // "." (current folder) and "" (from "//" or a leading "/") are
      // skipped.
      parts.add(part);
    }
  }
  return parts.join('/');
}
