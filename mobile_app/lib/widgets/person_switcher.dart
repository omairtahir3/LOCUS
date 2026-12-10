import 'package:flutter/material.dart';

import '../services/selected_user_service.dart';
import '../theme/app_theme.dart';

/// Who the caregiver is looking at, asked once at the top of the app.
///
/// Every caregiver screen used to carry its own copy of this: Activity,
/// Location, Keyframes, Medication and Memory each had a DropdownButton in
/// their own AppBar, five controls over one value. They agreed, because they
/// all read SelectedUserService, but a person who changed it on Location had
/// no reason to expect Medication to have changed too, and a person who
/// wanted to change it had to find a different-looking control on each page.
///
/// This is the web's PersonSwitcher, in the place the web puts it: the top
/// bar, above the content, visible on every screen. Change it here and every
/// screen below follows, because they were all already listening.
///
/// It takes a row of its own rather than a slot in the AppBar's actions. The
/// name of the person whose day you are reading is not an icon button, and at
/// 360dp there is no room beside a centred mark, a bell and a settings
/// button for one that would still be readable.
class PersonSwitcherBar extends StatelessWidget implements PreferredSizeWidget {
  const PersonSwitcherBar({super.key});

  static const double _height = 44;

  @override
  Size get preferredSize => const Size.fromHeight(_height);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: SelectedUserService(),
      builder: (context, _) {
        final service = SelectedUserService();
        final people = service.monitoringUsers;
        // Nobody to choose between is not a choice. One person is not either,
        // but their name still answers "whose day is this", which is the
        // question every screen below is an answer to.
        if (people.isEmpty) return const SizedBox(height: 0);

        final selected = service.selectedUser;
        final name = (selected?['name'] ?? 'Select someone').toString();
        final only = people.length == 1;

        return Container(
          height: _height,
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border(top: BorderSide(color: AppColors.borderLight)),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              onTap: only ? null : () => _pick(context, people, selected),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.visibility_outlined,
                        size: 16, color: AppColors.textSecondary),
                    const SizedBox(width: 7),
                    Text('Showing',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.textSecondary)),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 170),
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary),
                      ),
                    ),
                    if (!only)
                      Icon(Icons.expand_more_rounded,
                          size: 18, color: AppColors.textSecondary),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _pick(
      BuildContext context, List people, Map<String, dynamic>? selected) async {
    final chosen = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              child: Text('Whose day are you looking at?',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary)),
            ),
            for (final p in people)
              ListTile(
                leading: Icon(
                  p['_id'] == selected?['_id']
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: p['_id'] == selected?['_id']
                      ? AppColors.primary
                      : AppColors.textMuted,
                ),
                title: Text((p['name'] ?? 'Unnamed').toString(),
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: p['email'] == null
                    ? null
                    : Text(p['email'].toString(),
                        style: TextStyle(
                            fontSize: 13, color: AppColors.textMuted)),
                onTap: () => Navigator.pop(ctx, p['_id'] as String?),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen != null) await SelectedUserService().setSelectedUser(chosen);
  }
}
