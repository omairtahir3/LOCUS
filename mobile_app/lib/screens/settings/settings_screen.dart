import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_controller.dart';
import '../../widgets/privacy_control.dart';
import '../../services/api_service.dart';
import '../../services/location_service.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'map_picker_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic>? _user;

  @override
  void initState() {
    super.initState();
    _user = ApiService.user;
  }

  Future<void> _updatePref(String key, bool val) async {
    if (_user == null) return;
    final prefs = Map<String, dynamic>.from(_user!['notification_prefs'] ?? {});
    prefs[key] = val;
    setState(() {
      _user!['notification_prefs'] = prefs;
    });
    try {
      await ApiService.updatePreferences(prefs);
    } catch (e) {
      prefs[key] = !val;
      if (mounted) setState(() { _user!['notification_prefs'] = prefs; });
    }
  }

  /// Change where the app looks for the backend, and say at once whether it is
  /// there. A wrong address showed up as every screen being empty, with nothing
  /// anywhere saying the phone could not reach the machine at all.
  Future<void> _editServer() async {
    final ctrl = TextEditingController(text: ApiService.serverOverride ?? ApiService.baseUrl);
    String? status;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Server address'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'The computer running LOCUS, on this wifi. Find it with ipconfig. '
                'It changes whenever the router hands out a new lease.',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autocorrect: false,
                decoration: const InputDecoration(hintText: '172.20.10.4', border: OutlineInputBorder()),
              ),
              if (status != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    status!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: status!.startsWith('Reachable') ? AppColors.success : AppColors.danger,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                setLocal(() => status = 'Checking...');
                final ok = await ApiService.pingServer(_normalise(ctrl.text));
                setLocal(() => status = ok ? 'Reachable' : 'No answer from there');
              },
              child: const Text('Test'),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (saved == true) {
      await ApiService.setServerOverride(ctrl.text);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Now using ${ApiService.baseUrl}')));
    }
  }

  /// Accepts what somebody reads off ipconfig and fills in the rest.
  String? _normalise(String raw) {
    var v = raw.trim();
    if (v.isEmpty) return null;
    if (!v.startsWith('http')) v = 'http://$v';
    if (!RegExp(r':\d+').hasMatch(v.split('//').last)) v = '$v:5000';
    if (!v.endsWith('/api')) v = '$v/api';
    return v;
  }


  @override
  Widget build(BuildContext context) {
    final user = _user;
    final name = user?['name'] ?? 'User';
    final email = user?['email'] ?? '';
    final role = ApiService.userRole;
    final isElderly = role == 'elderly';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Profile card
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: Row(
              children: [
                user?['picture'] != null && user!['picture'].toString().isNotEmpty
                    ? ClipOval(
                        child: Image.network(
                          user['picture'],
                          width: 56,
                          height: 56,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) => CircleAvatar(
                            radius: 28,
                            backgroundColor: AppColors.primary,
                            child: Text(name.substring(0, 1).toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      )
                    : CircleAvatar(radius: 28, backgroundColor: AppColors.primary, child: Text(name.substring(0, 1).toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w700))),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                      Text(email, style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                        decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(20)),
                        child: Text(
                          role == 'caregiver' ? 'Family Member' : role == 'elderly' ? 'Elderly User' : 'Normal User',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.primaryDark),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Link Caregiver — only for elderly users
          if (isElderly) ...[
            _LinkCaregiverSection(),
            const SizedBox(height: 20),
          ],

          // Notification preferences
          // Privacy, above Notifications: what the camera must NOT see comes
          // before how loudly it tells anybody what it saw.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Row(children: [
                  Icon(Icons.shield_outlined, size: 18, color: AppColors.primary),
                  SizedBox(width: 10),
                  Text('Privacy', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                ]),
                SizedBox(height: 16),
                PrivacyControl(),
              ],
            ),
          ),
          const SizedBox(height: 20),

          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(Icons.notifications_outlined, size: 18, color: AppColors.primary),
                  const SizedBox(width: 10),
                  const Text('Notifications', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                ]),
                const SizedBox(height: 16),
                _toggleRow('Push Notifications', 'Get push alerts', user?['notification_prefs']?['push'] ?? true, (val) => _updatePref('push', val)),
                _toggleRow('Missed Dose Alerts', 'Alert when a dose is missed', user?['notification_prefs']?['missed_dose'] ?? true, (val) => _updatePref('missed_dose', val)),
                _toggleRow('Emergency Alerts', 'Panic button notifications', user?['notification_prefs']?['emergency'] ?? true, (val) => _updatePref('emergency', val)),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Appearance. Three choices rather than a switch, and System is the
          // default: this app gets opened at every hour and the phone already
          // knows which one is wanted at 3am. The other two are for when it
          // is wrong.
          Container(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListTile(
                  leading: Icon(Icons.brightness_6_outlined, color: AppColors.primary),
                  title: const Text('Appearance',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('Light, dark, or whatever this phone is set to',
                      style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _themeTile('light', 'Light'),
                      const SizedBox(width: 10),
                      _themeTile('system', 'System'),
                      const SizedBox(width: 10),
                      _themeTile('dark', 'Dark'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Where the backend is. First, because when this is wrong every other
          // screen is simply empty and none of them say why.
          Container(
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: ListTile(
              leading: const Icon(Icons.dns_outlined, color: AppColors.primary),
              title: const Text('Server address', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(ApiService.baseUrl, style: const TextStyle(fontSize: 13)),
              trailing: const Icon(Icons.chevron_right),
              onTap: _editServer,
            ),
          ),
          const SizedBox(height: 20),


          // Personal Belongings / Exemplar Items
          Container(
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: ListTile(
              leading: const Icon(Icons.inventory_2_outlined, color: AppColors.primary),
              title: const Text('Personal Belongings', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Enroll & manage items for AI visual tracking', style: TextStyle(fontSize: 13)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.pushNamed(context, '/my-items');
              },
            ),
          ),
          const SizedBox(height: 20),

          if (role == 'caregiver' || role == 'user') ...[
            Container(
              decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
              child: ListTile(
                leading: const Icon(Icons.people, color: AppColors.primary),
                title: const Text('Manage Relationships', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Merge duplicates or review faces', style: TextStyle(fontSize: 13)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pushNamed(context, '/relationships-manage');
                },
              ),
            ),
            const SizedBox(height: 20),
          ],

          if (role == 'elderly') ...[
            // Set Home Location
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(Icons.home, size: 18, color: AppColors.primary),
                    const SizedBox(width: 10),
                    const Text('Home Location', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                  ]),
                  const SizedBox(height: 8),
                  // A present home_location was taken to mean a usable pair
                  // of numbers, and it does not: this account has the key
                  // with null coordinates under it, and toStringAsFixed on
                  // null threw and took the whole Settings screen with it --
                  // a red error page where the appearance control lives.
                  // Both numbers, or the empty state; a half-saved location
                  // is not a location.
                  Builder(builder: (_) {
                    final home = user?['home_location'];
                    final lat = (home is Map ? home['lat'] : null) as num?;
                    final lng = (home is Map ? home['lng'] : null) as num?;
                    return Text(
                      lat != null && lng != null
                        ? 'Saved Location: ${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}'
                        : 'No home location saved. Needed for "Take Me Home" feature.',
                      style: TextStyle(fontSize: 13, color: AppColors.textMuted)
                    );
                  }),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        try {
                          final LatLng? pickedLocation = await Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const MapPickerScreen()),
                          );
                          if (pickedLocation != null) {
                            final res = await ApiService.setHomeLocation(pickedLocation.latitude, pickedLocation.longitude);
                            if (res['statusCode'] == 200) {
                              if (mounted) {
                                setState(() { _user = ApiService.user; });
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Home location saved!')));
                              }
                            }
                          }
                        } catch (e) {
                          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
                        }
                      },
                      icon: const Icon(Icons.map, size: 18),
                      label: const Text('Pick Home Location on Map'),
                    ),
                  )
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],

          // App info
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(Icons.info_outline, size: 18, color: AppColors.primary),
                  const SizedBox(width: 10),
                  const Text('About', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                ]),
                const SizedBox(height: 12),
                _infoRow('Version', '1.0.0'),
                _infoRow('Author', 'LOCUS Team'),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Sign out
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () async {
                await ApiService.clearToken();
                if (context.mounted) Navigator.pushReplacementNamed(context, '/login');
              },
              icon: const Icon(Icons.logout, color: AppColors.danger),
              label: const Text('Sign Out', style: TextStyle(color: AppColors.danger)),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                side: BorderSide(color: AppColors.danger.withValues(alpha: 0.3)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }

  /// One theme choice, shown as a miniature of what it does.
  ///
  /// A SegmentedButton named the three options and showed nothing, which on a
  /// setting whose entire subject is what the app looks like is the one thing
  /// it could usefully have done. These are the real palettes -- the ground
  /// and two cards, read from AppPalette rather than written out again -- so
  /// the preview cannot drift from the thing it previews, and System shows
  /// both halves because that is what System means.
  Widget _themeTile(String value, String label) {
    final selected = ThemeController.instance.choice == value;
    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        label: label,
        child: InkWell(
          onTap: () async {
            await ThemeController.instance.set(value);
            if (mounted) setState(() {});
          },
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 64,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: selected ? AppColors.primary : AppColors.border,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: _ThemePreview(value: value),
                ),
                const SizedBox(height: 7),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (selected) ...[
                      Icon(Icons.check_circle_rounded,
                          size: 14, color: AppColors.primary),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? AppColors.primaryText
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toggleRow(String title, String desc, bool initial, Function(bool) onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                Text(desc, style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
              ],
            ),
          ),
          Switch(value: initial, onChanged: onChanged, activeTrackColor: AppColors.primary),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
          Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

// ── Link Caregiver Section (elderly only) ───────────────────────────────
class _LinkCaregiverSection extends StatefulWidget {
  @override
  State<_LinkCaregiverSection> createState() => _LinkCaregiverSectionState();
}

class _LinkCaregiverSectionState extends State<_LinkCaregiverSection> {
  final _emailCtrl = TextEditingController();
  bool _loading = false;
  String? _message;
  bool _success = false;

  Future<void> _link() async {
    if (_emailCtrl.text.isEmpty) return;
    setState(() { _loading = true; _message = null; });
    try {
      final res = await ApiService.linkCaregiver(_emailCtrl.text.trim());
      if (res['statusCode'] == 200) {
        setState(() { _success = true; _message = 'Caregiver linked successfully!'; });
        _emailCtrl.clear();
      } else {
        setState(() { _success = false; _message = res['data']?['error'] ?? 'Failed to link caregiver'; });
      }
    } catch (_) {
      setState(() { _success = false; _message = 'Connection error'; });
    } finally {
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.link, size: 18, color: AppColors.primary),
            const SizedBox(width: 10),
            const Text('Link a Caregiver', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ]),
          const SizedBox(height: 8),
          Text('Enter your family member\'s email to let them monitor your medication and activities.', style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(hintText: 'Caregiver\'s email', contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                onPressed: _loading ? null : _link,
                style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
                child: _loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Text('Link'),
              ),
            ],
          ),
          if (_message != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _success ? AppColors.success.withValues(alpha: 0.1) : AppColors.danger.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(_message!, style: TextStyle(fontSize: 13, color: _success ? AppColors.success : AppColors.danger)),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }
}

/// A phone-shaped scrap of a theme: its page, with two cards on it.
///
/// The colours come straight out of AppPalette, so this is the app's real
/// ground and real card surface at a small size rather than an approximation
/// of them. Light draws the gradient the web paints, because the flat
/// midpoint is exactly the thing LocusGround exists to stop showing.
class _ThemePreview extends StatelessWidget {
  const _ThemePreview({required this.value});

  final String value;

  @override
  Widget build(BuildContext context) {
    switch (value) {
      case 'light':
        return const _PaletteChip(AppPalette.light);
      case 'dark':
        return const _PaletteChip(AppPalette.dark);
      default:
        // System is both, split down the middle -- the honest picture of a
        // setting that is whichever one the phone is on right now.
        return const Row(
          children: [
            Expanded(child: _PaletteChip(AppPalette.light, half: true)),
            Expanded(child: _PaletteChip(AppPalette.dark, half: true)),
          ],
        );
    }
  }
}

class _PaletteChip extends StatelessWidget {
  const _PaletteChip(this.p, {this.half = false});

  final AppPalette p;
  final bool half;

  @override
  Widget build(BuildContext context) {
    final light = p.brightness == Brightness.light;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: light ? AppColors.pageGradient : null,
        color: light ? null : p.background,
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(half ? 5 : 9, 9, half ? 5 : 9, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _bar(10),
            const SizedBox(height: 5),
            Expanded(child: _bar(null)),
          ],
        ),
      ),
    );
  }

  Widget _bar(double? height) => Container(
        height: height,
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: p.border, width: 0.5),
        ),
      );
}
