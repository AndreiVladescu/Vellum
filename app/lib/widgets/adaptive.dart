import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'page_insets.dart';

/// The width from which a page has room for columns side by side (Material's
/// "expanded" size): a book's page, the insights and Preferences. The main
/// screen has its own rule, because its bar needs more (`LibraryBar`).
const double wideFrom = 840;

/// How wide a list or settings page grows before it stops and centres itself.
///
/// Past this a line of text is too long to read comfortably and a switch at
/// the end of a row is a long way from the words it belongs to.
const double readableWidth = 720;

/// [pageInsets], plus enough side padding to centre the content in
/// [maxWidth] once the window is wider than that.
///
/// **Padding, not a `Center` around the list.** Wrapping the scroll view would
/// shrink it too: the scrollbar would float in the middle of the window and the
/// mouse wheel would do nothing over the empty margins. Padding *inside* the
/// scroll view keeps it full-width and only moves the content.
///
/// Measures the window, which suits a page pushed with `Navigator.push`. A list
/// that has only part of it passes that width as [available].
EdgeInsets readableInsets(
  BuildContext context,
  EdgeInsets base, {
  double maxWidth = readableWidth,
  double? available,
}) =>
    pageInsets(context, base) +
    _centring(available ?? MediaQuery.sizeOf(context).width, maxWidth);

EdgeInsets _centring(double available, double maxWidth) =>
    EdgeInsets.symmetric(horizontal: math.max(0, (available - maxWidth) / 2));
