import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/locus_mark.dart';

/// The step after an elderly account is created: who is looking after you?
///
/// This used to live only in Settings, five taps in, next to the server
/// address and the notification toggles. For the one role whose whole
/// description is "Link family caregivers" that is the wrong place: nothing
/// about the app works as intended until the link exists -- no alerts reach
/// anybody, the Location screen hides itself, and a fall or an SOS has
/// nowhere to go -- and expecting the person this app is designed for to go
/// looking for it in Settings is expecting the thing the app exists to help
/// with.
///
/// So it is asked once, here, on the way in. Skippable, because a caregiver
/// may not have signed up yet and a registration that cannot be finished is
/// worse than an unlinked account; the Settings section stays exactly where
/// it was for that case and for adding a second one later.
class LinkCaregiverScreen extends StatefulWidget {
  const LinkCaregiverScreen({super.key});

  @override
  State<LinkCaregiverScreen> createState() => _LinkCaregiverScreenState();
}

class _LinkCaregiverScreenState extends State<LinkCaregiverScreen> {
  final _emailCtrl = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  void _toHome() => Navigator.pushReplacementNamed(context, '/home');

  Future<void> _link() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty) {
      setState(() => _error = 'Enter their email address first.');
      return;
    }
    setState(() { _loading = true; _error = null; });
    try {
      final res = await ApiService.linkCaregiver(email);
      if (!mounted) return;
      if (res['statusCode'] == 200) {
        // So caregiver_ids is right before the first screen reads it: the
        // 'Where I am' tile and the SOS target both test the link, and a
        // stale user object would hide a screen this person just earned.
        await ApiService.refreshMe();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res['data']?['message'] ?? 'Caregiver linked.')),
        );
        _toHome();
      } else {
        setState(() => _error = res['data']?['error'] ?? 'Could not link that email.');
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Connection error. Is the backend running?');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,   // LocusGround paints the page
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Center(child: LocusMark(height: 34)),
              const SizedBox(height: 36),
              Text(
                'Who looks after you?',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  height: 1.15,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Give us the email of the family member who will keep an eye on '
                'things. They can see your medication and your day, and they are '
                'who LOCUS calls if you press SOS.',
                style: TextStyle(fontSize: 15, height: 1.45, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 28),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Family member's email",
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary)),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _emailCtrl,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _loading ? null : _link(),
                      decoration: const InputDecoration(
                        hintText: 'name@example.com',
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline, size: 17, color: AppColors.dangerText),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(_error!,
                                style: TextStyle(fontSize: 13.5, color: AppColors.dangerText)),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton(
                        onPressed: _loading ? null : _link,
                        child: _loading
                            ? const SizedBox(
                                width: 18, height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white))
                            : const Text('Link this caregiver',
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Center(
                child: TextButton(
                  onPressed: _loading ? null : _toHome,
                  // Says where it goes and what it costs. "Skip" on its own
                  // reads as "this step does not matter", and it does.
                  child: Text(
                    "I'll add someone later in Settings",
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
