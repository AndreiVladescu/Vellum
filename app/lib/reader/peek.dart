/// Decides when a reader opened to *look* at a page starts moving the
/// bookmark.
///
/// A search hit opens the book at the page it matched on. Arriving there is
/// not reading there, so the saved place stays where it was until the page is
/// really turned; from then on every page counts, the first one included.
class Peek {
  /// [looking] is whether the reader was opened at a page to look at. In an
  /// ordinary opening every page counts from the first.
  Peek({required this._looking});

  bool _looking;

  /// The page looked at. The one arrived at, not the one asked for: a hit past
  /// the end of this copy lands on its last page.
  int? _at;

  /// Whether the reader being on [page] is a place to save.
  ///
  /// [settling] says the view is still being framed. The page can change under
  /// it then, with nobody having turned it.
  bool counts(int page, {bool settling = false}) {
    if (!_looking) return true;
    if (_at == null || settling) {
      _at = page;
      return false;
    }
    if (page == _at) return false;
    _looking = false;
    return true;
  }
}
