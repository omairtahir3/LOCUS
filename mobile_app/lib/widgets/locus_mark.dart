import 'package:flutter/material.dart';

/// The LOCUS wordmark, in whichever theme is on.
///
/// assets/images/logo.png is the original mark: dark ink on transparent. On a
/// light bar that is exactly right and it is used as-is. On a dark one it
/// disappears, so dark theme flattens it to white -- the same thing index.css
/// does on the web, where the dock and the auth card share one rule:
///
///     html[data-theme="dark"] .dock-mark img { filter: brightness(0) invert(1) }
///
/// srcIn against white is that filter: every opaque pixel becomes white
/// whatever colour it started as, and every transparent one stays
/// transparent. Written that way rather than as a second, white PNG so there
/// is still one logo file to replace, and so a redrawn mark keeps working.
class LocusMark extends StatelessWidget {
  const LocusMark({super.key, this.height, this.width});

  final double? height;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final img = Image.asset(
      'assets/images/logo.png',
      height: height,
      width: width,
      fit: BoxFit.contain,
    );
    if (Theme.of(context).brightness != Brightness.dark) return img;
    return ColorFiltered(
      colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
      child: img,
    );
  }
}
