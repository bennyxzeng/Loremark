import 'dart:typed_data';

import 'package:xml/xml.dart';

import 'epub_package.dart';

// OVERVIEW
// This file answers one question for the library screen: "what should the
// shelf show for this book?" It gets the title, the first author, and the
// cover image bytes out of an EPUB. It does no unzipping or path handling
// itself; that is all in EpubPackage (epub_package.dart). This file only
// queries the parsed OPF (package document) XML.
//
// Called from BookRepository.importEpub when a book is imported. The cover
// bytes are then written to disk, and Book stores coverPath.

/// What the library shows for a book, read from the EPUB's package document.
// An immutable value object (const constructor, all fields final). It holds
// data only and has no behavior.
class EpubMetadata {
  const EpubMetadata({
    required this.title,
    required this.author,
    required this.cover,
    required this.coverExtension,
  });

  // title is non-nullable: if the EPUB has no <dc:title>, the caller's
  // fallbackTitle (the file name) is used, so a book always has a title.
  final String title;
  // Nullable: many EPUBs have no <dc:creator>.
  final String? author;
  // Raw image bytes (jpg/png/...). Null when the EPUB has no cover or the
  // cover file is missing from the zip.
  final Uint8List? cover;

  /// File extension for [cover], such as `jpg`.
  // Kept so the repository can save the cover as e.g. "<id>.jpg" and
  // Image.file can decode it.
  final String? coverExtension;
}

/// Reads the title, first author, and cover of the EPUB in [bytes].
///
/// Throws a [FormatException] if [bytes] is not an EPUB.
// The FormatException really comes from EpubPackage.fromBytes. The library
// screen catches it and shows "That file isn't an EPUB Loremark can read."
EpubMetadata readEpubMetadata(
  Uint8List bytes, {
  // A required *named* parameter. The call site reads as
  // readEpubMetadata(bytes, fallbackTitle: name), which makes clear what the
  // string is for.
  required String fallbackTitle,
}) {
  final package = EpubPackage.fromBytes(bytes);
  final opf = package.opf; // package document (metadata)

  // A local helper function (a closure over `opf`). Given a tag name like
  // 'title' it returns the trimmed text of the FIRST matching element, or
  // null if there is none or it is blank.
  //
  // namespaceUri: '*' is important. In the OPF these tags are really
  // <dc:title> and <dc:creator>, in the Dublin Core namespace
  // (http://purl.org/dc/elements/1.1/). Matching on the local name with any
  // namespace means we don't depend on the prefix the publisher chose.
  //
  // `.firstOrNull?.innerText` uses null-aware chaining: if there is no
  // element, the whole expression is null instead of throwing.
  String? text(String name) {
    final value = opf
        .findAllElements(name, namespaceUri: '*')
        .firstOrNull
        ?.innerText
        .trim();
    // Treat "" the same as missing, so `?? fallbackTitle` below still applies
    // to <dc:title></dc:title>.
    return value == null || value.isEmpty ? null : value;
  }

  // Cover lookup in three steps, each of which can produce null:
  //  1. _coverHref: find the manifest href of the cover (relative to the OPF).
  //  2. package.resolve: turn it into a full path inside the zip
  //     (e.g. "images/cover.jpg" -> "OEBPS/images/cover.jpg").
  //  3. archive.findFile: get the bytes. Null if the manifest points at a
  //     file that isn't in the zip (broken EPUB). We skip the cover instead
  //     of failing the import.
  final coverHref = _coverHref(opf);
  final coverPath = coverHref == null ? null : package.resolve(coverHref);
  final cover = coverPath == null
      ? null
      : package.archive.findFile(coverPath)?.content;

  return EpubMetadata(
    title: text('title') ?? fallbackTitle,
    // Only the FIRST creator is used ("first author" in the doc comment).
    // Co-authors are ignored.
    author: text('creator'),
    cover: cover,
    // `coverPath!` is safe: cover can only be non-null if coverPath was
    // non-null (see above), but the compiler can't prove that, hence the `!`.
    // The extension is taken from the path, not the media-type, e.g.
    // "OEBPS/Images/Cover.JPG" -> "jpg".
    coverExtension: cover == null
        ? null
        : coverPath!.split('.').last.toLowerCase(),
  );
}

/// The manifest href of the cover image: EPUB 3 marks it with a
/// `cover-image` property, EPUB 2 names it in a `cover` meta tag.
// Two standards, two ways to mark the cover:
//   EPUB 3: <item id="c" href="cover.jpg" properties="cover-image"/>
//   EPUB 2: <meta name="cover" content="c"/>  plus  <item id="c" href="..."/>
//           (the meta gives the manifest item's ID, not the href, so this
//           takes two lookups)
// EPUB 3 is checked first; EPUB 2 is the fallback for older books.
//
// The leading underscore makes this function private to this file
// (library-private in Dart).
String? _coverHref(XmlDocument opf) {
  // .toList() so `items` can be iterated twice (EPUB 3 check, then EPUB 2
  // lookup) without searching the XML tree again.
  final items = opf.findAllElements('item', namespaceUri: '*').toList();
  // `properties` is a space-separated list, e.g. "cover-image svg", so we
  // split it and check membership instead of using ==.
  final epub3 = items.where(
    (item) => (item.getAttribute('properties') ?? '')
        .split(' ')
        .contains('cover-image'),
  );
  if (epub3.isNotEmpty) return epub3.first.getAttribute('href');

  // EPUB 2 fallback: find <meta name="cover" content="ID"> and read the ID...
  final coverId = opf
      .findAllElements('meta', namespaceUri: '*')
      .where((meta) => meta.getAttribute('name') == 'cover')
      .firstOrNull
      ?.getAttribute('content');
  // ...then find the manifest item with that ID and return its href.
  // Edge case: if there is no cover meta, coverId is null, and an <item>
  // that has no id attribute would match (null == null). Valid EPUBs always
  // give items an id, so in practice this returns null.
  return items
      .where((item) => item.getAttribute('id') == coverId)
      .firstOrNull
      ?.getAttribute('href');
}
