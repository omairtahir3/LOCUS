import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/location_service.dart';
import '../../services/voice_call_service.dart';
import '../../theme/app_theme.dart';
import '../../services/sos_voice.dart';
import '../chat/chat_screen.dart';

/// Everything for getting help, on one screen.
///
/// The SOS button used to sit on the dashboard between the camera link and
/// the day's cards, which is the wrong place for it twice over: it competed
/// for attention with things nobody needs in an emergency, and it scrolled.
/// A wearer who is lost should not be reading a dashboard.
///
/// So it is its own destination, first in the bar after Today, under the
/// icon Material reserves for exactly this. Three ways to reach somebody,
/// biggest first: raise the alarm, speak to them, write to them.
///
/// The styling is deliberately unlike the rest of the app. Every other screen
/// is pale cards on mint; this one is a red field you cannot mistake for
/// anything else, because recognising it in a hurry is the whole job.
class EmergencyScreen extends StatefulWidget {
  const EmergencyScreen({super.key});

  @override
  State<EmergencyScreen> createState() => _EmergencyScreenState();
}

class _EmergencyScreenState extends State<EmergencyScreen> {
  bool _sending = false;
  List<dynamic> _caregivers = const [];

  @override
  void initState() {
    super.initState();
    _loadCaregivers();
  }

  Future<void> _loadCaregivers() async {
    try {
      final list = await ApiService.getLinkedCaregivers();
      if (mounted) setState(() => _caregivers = list);
    } catch (_) {
      // An empty list is handled everywhere below; a failure here must not
      // stop the SOS button from working.
    }
  }

  Map<String, dynamic>? get _first =>
      _caregivers.isEmpty ? null : Map<String, dynamic>.from(_caregivers.first);

  Future<void> _raise() async {
    // Confirm first. This rings somebody's phone and shares a location, and
    // a pocket-press should not do that -- but the confirmation is one large
    // button, not a paragraph.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tell your caregiver you need help?'),
        content: const Text(
            'They will see where you are and be able to call you.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Yes, send it'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _sending = true);
    try {
      // Position if we can get it, but never block on it: an alert without
      // coordinates still reaches somebody, and one that waited for a GPS fix
      // indoors might not arrive at all.
      double? lat, lng;
      try {
        final pos = await LocationService().getCurrentPosition();
        lat = pos?.latitude;
        lng = pos?.longitude;
      } catch (_) {/* no fix; send without one */}

      await ApiService.triggerEmergencySos(lat: lat, lng: lng);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Your caregiver has been told. Stay where you are.'),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not send it: $e')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _call() async {
    final c = _first;
    if (c == null) return _noCaregiver();
    try {
      await VoiceCallService().call(
          c['_id'].toString(), c['name']?.toString() ?? 'Caregiver',
          sos: true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not start the call: $e')));
      }
    }
  }

  void _chat() {
    final c = _first;
    if (c == null) return _noCaregiver();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          recipientId: c['_id'].toString(),
          recipientName: c['name']?.toString() ?? 'Caregiver',
        ),
      ),
    );
  }

  void _noCaregiver() {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Nobody is linked to your account yet. '
          'Add a caregiver in Settings.'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final name = _first?['name']?.toString();

    return Scaffold(
      backgroundColor: Colors.transparent, // LocusGround paints the page
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          children: [
            // Page ink: the heading and its line sit on the mint ground.
            Text('Need help?',
                style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    color: AppColors.pageText)),
            const SizedBox(height: 6),
            Text(
              name == null
                  ? 'Nobody is looking after your account yet.'
                  : '$name is looking after you.',
              style: TextStyle(fontSize: 15, color: AppColors.pageTextMuted),
            ),
            const SizedBox(height: 22),

            // The alarm. Deliberately the largest thing on the screen.
            _Big(
              onTap: _sending ? null : _raise,
              icon: Icons.emergency_rounded,
              label: _sending ? 'Sending...' : "I'm lost / Need help",
              sub: 'Tells your caregiver and shares where you are',
            ),
            const SizedBox(height: 14),

            // Then the two quieter ways to reach the same person.
            _Small(
              onTap: _call,
              icon: Icons.call_rounded,
              label: name == null ? 'Call your caregiver' : 'Call $name',
              sub: 'Talk to them now',
            ),
            const SizedBox(height: 10),
            _Small(
              onTap: _chat,
              icon: Icons.chat_bubble_outline_rounded,
              label: name == null ? 'Message your caregiver' : 'Message $name',
              sub: 'Read what they sent, or write back',
            ),
            const SizedBox(height: 18),

            // Hands free. Someone who has fallen, or who cannot find the
            // phone in their pocket, cannot press the button above -- which
            // is the case this exists for, so it belongs on this screen and
            // not only on Today.
            const _VoiceSosRow(),
          ],
        ),
      ),
    );
  }
}

/// The alarm button: red, tall, and unlike anything else in the app.
class _Big extends StatelessWidget {
  const _Big({
    required this.onTap,
    required this.icon,
    required this.label,
    required this.sub,
  });

  final VoidCallback? onTap;
  final IconData icon;
  final String label;
  final String sub;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFFEF4444), Color(0xFFD32F2F)],
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: AppColors.danger.withAlpha(90),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            children: [
              Icon(icon, color: Colors.white, size: 44),
              const SizedBox(height: 10),
              Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(sub,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Color(0xFFFFE4E4), fontSize: 14, height: 1.3)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Call and message: the app's own card, so only the alarm shouts.
class _Small extends StatelessWidget {
  const _Small({
    required this.onTap,
    required this.icon,
    required this.label,
    required this.sub,
  });

  final VoidCallback onTap;
  final IconData icon;
  final String label;
  final String sub;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primaryLight,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: AppColors.primaryDark, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary)),
                    const SizedBox(height: 2),
                    Text(sub,
                        style: TextStyle(
                            fontSize: 13.5, color: AppColors.textMuted)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: AppColors.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// The "I'm lost" listener's switch, wherever it is shown.
///
/// Reads SosVoice, which HomeScreen publishes to. The listener itself lives
/// there; this is a second window onto the same switch, so the two screens
/// cannot disagree about whether the microphone is armed.
class _VoiceSosRow extends StatelessWidget {
  const _VoiceSosRow();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: SosVoice.instance,
      builder: (context, _) {
        final v = SosVoice.instance;
        final label = !v.armed
            ? "Or just say \"I'm lost\""
            : (v.hearing
                ? "Listening - say \"I'm lost\""
                : 'Listening starts again in a moment');

        return Container(
          padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Icon(v.hearing ? Icons.mic : Icons.mic_none,
                  size: 22,
                  color: v.hearing ? AppColors.danger : AppColors.textSecondary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: v.hearing
                        ? AppColors.danger
                        : AppColors.textSecondary,
                  ),
                ),
              ),
              Switch(
                value: v.armed,
                // Disabled until HomeScreen has mounted and handed over its
                // setter. On this app's bottom bar every tab stays mounted,
                // so in practice it is ready before this screen is reachable.
                onChanged: v.ready ? (on) => v.set(on) : null,
              ),
            ],
          ),
        );
      },
    );
  }
}
