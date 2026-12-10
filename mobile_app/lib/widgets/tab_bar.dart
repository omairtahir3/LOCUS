import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../theme/app_theme.dart';

/// The web's `.tabbar`, which is what the dock becomes under 900px.
///
/// It is a FLOATING bar, not an edge-to-edge one: index.css insets it 12px on
/// each side and 12px plus the safe area from the bottom, rounds it to
/// --radius-xl, fills it with white at 86% behind a blur, and gives it a
/// 1px white border and two stacked shadows. The active destination is a
/// teal-tinted chip rather than a coloured glyph, so which tab you are on
/// survives greyscale.
///
///     .tabbar { left: 12px; right: 12px; bottom: 12px + safe-area;
///               padding: 6px; border-radius: 24px;
///               background: rgba(255,255,255,.86); backdrop-filter: blur(16px) }
///     .tabbar a { min-height: 52px; border-radius: 12px; font-size: 13px }
///     .tabbar a.is-active { background: var(--primary-light);
///                           color: var(--primary-dark); font-weight: 600 }
///
/// Bottom rather than top for the reason the web gives: on a phone held
/// one-handed the top of the screen is the hardest place to reach, and this
/// audience includes people with limited dexterity.
class LocusTabBar extends StatelessWidget {
  const LocusTabBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
  });

  final List<LocusTab> items;
  final int currentIndex;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    return Padding(
      // The web's 12px each side, back now that the labels are gone and
      // width is no longer what decides whether the bar is readable.
      padding: EdgeInsets.only(left: 12, right: 12, bottom: 12 + bottom),
      child: ClipRRect(
        // --radius-xl
        borderRadius: BorderRadius.circular(24),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: AppColors.surface.withValues(alpha: 0.86),
              borderRadius: BorderRadius.circular(24),
              // --border, not white. A white hairline is the web's light
              // theme written out as a literal, and on a near-black dark
              // card it drew a bright ring round the bar.
              border: Border.all(color: AppColors.border),
              boxShadow: [
                BoxShadow(color: AppColors.shadow, blurRadius: 6, offset: const Offset(0, 2)),
                BoxShadow(
                  color: AppColors.shadow,
                  blurRadius: 36,
                  offset: const Offset(0, 16),
                  spreadRadius: -14,
                ),
              ],
            ),
            // A FIXED height, set here once.
            //
            // Scaffold hands its bottom slot loose constraints -- up to the
            // whole window -- and in Flutter almost everything expands to
            // fill those: a Column defaults to MainAxisSize.max, Center is
            // an Align, and a Container with an `alignment` expands too.
            // Fixing the child three times only moved which widget did the
            // expanding; the height is bounded here instead, so nothing
            // below can grow the bar whatever it is built from.
            //
            // 52 is the tab height (the touch floor for this audience),
            // plus the 6px padding above makes the bar 64 tall.
            child: SizedBox(
              height: 52,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < items.length; i++)
                    Expanded(child: _tab(context, i)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tab(BuildContext context, int i) {
    final it = items[i];
    final active = i == currentIndex;
    return Semantics(
      selected: active,
      button: true,
      label: it.label,
      child: InkWell(
        onTap: () => onTap(i),
        // --radius-md
        borderRadius: BorderRadius.circular(12),
        child: Container(
          // Safe to centre here: the SizedBox above gives this a tight 52,
          // so "expand to fill" expands to exactly the tab's own height.
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? AppColors.primaryLight : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          // Glyph only.
          //
          // The labels are gone because the bar could not hold them. Five
          // destinations at the 13px floor already clipped "Medication" to
          // "Medicati..." on a 360dp screen, and a caregiver now has SEVEN --
          // at 48dp a tab there is not room for a word at any size this
          // audience can read. A truncated label is not a shorter label, it
          // is a worse icon.
          //
          // The name is still there for anyone who needs it: Semantics above
          // carries it to a screen reader, and the Tooltip gives it on a long
          // press. What tells you where you are on screen is the tinted chip,
          // which is what the web's .tabbar uses too.
          child: Tooltip(
            message: it.label,
            child: it.avatar
                ? _Avatar(active: active)
                : Icon(active ? it.activeIcon : it.icon,
                    size: 24,
                    color: active ? AppColors.primaryDark : AppColors.textSecondary),
          ),
        ),
      ),
    );
  }
}

class LocusTab {
  const LocusTab({
    required this.icon,
    required this.activeIcon,
    required this.label,
    this.avatar = false,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;

  /// Draw the signed-in person's face here instead of [icon].
  ///
  /// The profile destination is the one tab that is about WHO you are rather
  /// than where you are going, and a face says that where a gear does not --
  /// it is also the one tab whose glyph nobody has to learn. Falls back to
  /// the initial when there is no picture, which is the same thing Settings
  /// does with the same field.
  final bool avatar;
}

/// The signed-in person's face, for the profile tab.
///
/// Reads the same `picture` field Settings shows, and falls back to the first
/// letter of their name the same way. Ringed when active, because a round
/// photo inside a rounded chip needs something to say it is selected that the
/// chip tint alone does not.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    final user = ApiService.user;
    final pic = user?['picture']?.toString();
    final name = (user?['name'] ?? '').toString().trim();
    final initial = name.isEmpty ? '?' : name[0].toUpperCase();

    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.primary,
        border: Border.all(
          color: active ? AppColors.primaryDark : Colors.transparent,
          width: 2,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: (pic != null && pic.isNotEmpty)
          ? Image.network(
              pic,
              fit: BoxFit.cover,
              // A broken or offline avatar must not leave a grey box where a
              // navigation control should be.
              errorBuilder: (_, __, ___) => _initial(initial),
              loadingBuilder: (_, child, progress) =>
                  progress == null ? child : _initial(initial),
            )
          : _initial(initial),
    );
  }

  Widget _initial(String c) => Center(
        child: Text(
          c,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
      );
}
