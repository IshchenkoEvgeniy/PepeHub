import 'dart:math' as math;
import 'dart:ui';

/// Where the top of the screen moves to show the next part of [page], or null
/// when its edge is already in view and it is time to turn the page. Screens
/// overlap a little so that the line at the edge is not lost.
double? pdfScreenStep(Rect visible, Rect page, {bool back = false}) {
  const edge = 2.0;
  final step = visible.height * .9;
  if (back) {
    return visible.top <= page.top + edge
        ? null
        : math.max(visible.top - step, page.top);
  }
  return visible.bottom >= page.bottom - edge
      ? null
      : math.min(visible.top + step, page.bottom - visible.height);
}
