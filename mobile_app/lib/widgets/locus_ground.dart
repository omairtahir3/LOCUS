import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The page, painted the way the web paints it.
///
/// index.css builds --page from two layers, not one:
///
///     --page:
///       radial-gradient(rgba(22,58,56,.055) 1px, transparent 1.6px) 0 0 / 22px 22px,
///       linear-gradient(168deg, #A4E1D7, #A9E0D4 34%, #B0DBCB 70%, #B7D3C1);
///
/// The app had the gradient's midpoint as a flat fill, because a Flutter
/// Color cannot hold a gradient and scaffoldBackgroundColor wants a Color.
/// Side by side with the site that reads as a different product: the four
/// stops and the dot grid are most of why the web's ground has any depth to
/// it, and a single mint slab has none.
///
/// Dark gets neither layer, and that is the web's choice too --
/// html[data-theme="dark"] sets --page to a flat #0B1E1D. A texture that is
/// a quiet suggestion on mint is mud at 5% on near-black.
///
/// ponytail: a Stack, a BoxDecoration and about twenty lines of canvas. No
/// package, no SVG asset, no shader -- the dots are a nested loop.
class LocusGround extends StatelessWidget {
  const LocusGround({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).brightness == Brightness.dark) {
      return ColoredBox(color: AppColors.background, child: child);
    }
    return Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: const BoxDecoration(gradient: AppColors.pageGradient),
            // Its own layer, so the ground is rastered once and the app
            // scrolling above it never re-records any of this.
            child: const RepaintBoundary(
              child: CustomPaint(painter: _Ground(), isComplex: true, willChange: false),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// The dot grid, plus the web's terrain: contour rings and memory ripples.
///
/// The web draws these behind every signed-in page (BackdropTiles) and the
/// phone had only the dots, so the two grounds did not look like the same
/// product. Same figures here: concentric rings in opposite corners and
/// ripples spreading from behind the hero, which is how a day's movement is
/// drawn on a map and what the pin in the mark already suggests.
///
/// Everything is LIGHT -- white at 7 to 11 per cent, the ink at 5.5 -- so it
/// reads as texture on the mint and disappears entirely under a card. A
/// container is opaque, so nothing here can overlap one; the risk is only
/// that it competes through the gaps, and these weights are chosen so it
/// does not.
class _Ground extends CustomPainter {
  const _Ground();

  /// rgba(22, 58, 56, .055). 0x0E is 14/255, which is that .055.
  static final _dot = Paint()..color = const Color(0x0E163A38);

  static final _ringLight = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..color = const Color(0x1CFFFFFF);          // white, 11%

  static final _ringDark = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..color = const Color(0x12115E59);          // deep teal, 7%

  static final _ripple = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..color = const Color(0x0E115E59);

  @override
  void paint(Canvas canvas, Size size) {
    // Contour rings, top-left and bottom-right, mostly off-canvas so only
    // the arcs cross the screen -- the same framing the web uses.
    final nw = Offset(-size.width * 0.18, -size.height * 0.06);
    for (var r = 60.0; r <= 330; r += 45) {
      canvas.drawCircle(nw, r, _ringLight);
    }
    final se = Offset(size.width * 1.16, size.height * 0.92);
    for (var r = 50.0; r <= 365; r += 45) {
      canvas.drawCircle(se, r, _ringDark);
    }

    // Ripples behind the top of the content.
    final c = Offset(size.width / 2, size.height * 0.22);
    for (final rx in const [150.0, 205.0, 260.0, 300.0]) {
      canvas.drawOval(
        Rect.fromCenter(center: c, width: rx * 2, height: rx * 0.9),
        _ripple,
      );
    }

    // The dot grid last, so it sits over the rings rather than under them.
    // 22px cell, 1px dot -- the `0 0 / 22px 22px` and the `1px` above.
    for (var y = 0.0; y < size.height; y += 22) {
      for (var x = 0.0; x < size.width; x += 22) {
        canvas.drawCircle(Offset(x, y), 1, _dot);
      }
    }
  }

  @override
  bool shouldRepaint(_Ground oldDelegate) => false;
}
