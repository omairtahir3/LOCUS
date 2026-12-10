import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import '../../services/api_service.dart';

import '../../services/selected_user_service.dart';

class CaregiverMedicationsScreen extends StatefulWidget {
  const CaregiverMedicationsScreen({super.key});

  @override
  State<CaregiverMedicationsScreen> createState() => _CaregiverMedicationsScreenState();
}

class _CaregiverMedicationsScreenState extends State<CaregiverMedicationsScreen> {
  List<dynamic> _schedule = [];
  List<dynamic> _history = [];
  bool _loadingData = false;

  void _onSelectedUserChanged() {
    if (mounted) {
      setState(() {});
      _loadMedData();
    }
  }

  @override
  void initState() {
    super.initState();
    SelectedUserService().addListener(_onSelectedUserChanged);
    _loadMedData();
  }

  @override
  void dispose() {
    SelectedUserService().removeListener(_onSelectedUserChanged);
    super.dispose();
  }

  String? get _selectedUser => SelectedUserService().selectedUser?['_id'];

  Future<void> _loadMedData() async {
    if (_selectedUser == null) {
      if (mounted) setState(() { _schedule = []; _history = []; });
      return;
    }
    setState(() => _loadingData = true);
    try {
      final schedule = await ApiService.getSchedule(userId: _selectedUser);
      final history = await ApiService.getDoseHistory(userId: _selectedUser, limit: 20);
      if (mounted) {
        setState(() { _schedule = schedule; _history = history; });
      }
    } catch (_) {} finally {
      if (mounted) setState(() => _loadingData = false);
    }
  }

  Future<void> _markAsTaken(dynamic item, {bool isHistory = false}) async {
    try {
      final logId = item['log_id'] ?? item['id'] ?? item['_id'];
      if (logId != null) {
        await ApiService.updateLog(logId.toString(), 'taken', notes: 'Marked as taken by caregiver');
      } else {
        // No log exists — create one
        await ApiService.recordDose(
          item['medication_id'].toString(),
          'taken',
          item['scheduled_time'] ?? '00:00',
          notes: 'Marked as taken by caregiver',
        );
      }
      _loadMedData();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to update: $e'), backgroundColor: AppColors.danger),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        await _loadMedData();
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Medications', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.pageText)),
                    SizedBox(height: 2),
                    Text('Schedules & History', style: TextStyle(color: AppColors.pageTextMuted, fontSize: 13)),
                  ]),
                ),
                // The person picker was here. It is PersonSwitcherBar at the
                // top of the shell now -- one control for every caregiver
                // screen rather than a different-looking one on each.
              ],
            ),
            const SizedBox(height: 24),

            if (SelectedUserService().isLoading)
              const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
            else if (SelectedUserService().monitoringUsers.isEmpty)
              _emptyState('No family members', 'Link family members to view their medications.', Icons.medication_outlined)
            else if (_selectedUser == null)
              _emptyState('Select a family member', 'Choose who you are looking at from the bar at the top.', Icons.medication_outlined)
            else ...[
              // Today's Schedule
              _sectionHeader("Today's Schedule", '${_schedule.length} doses'),
              const SizedBox(height: 10),
              if (_loadingData)
                const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
              else if (_schedule.isEmpty)
                _emptyState('No medications scheduled', 'No doses scheduled for today.', Icons.medication_outlined)
              else
                Container(
                  decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: _schedule.asMap().entries.map((e) => _buildScheduleItem(e.value, e.key)).toList(),
                  ),
                ),

              const SizedBox(height: 24),

              // History
              _sectionHeader('Recent History', '${_history.length} events'),
              const SizedBox(height: 10),
              if (_history.isEmpty)
                _emptyState('No history', 'No dose events recorded yet.', Icons.history)
              else
                Container(
                  decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: _history.asMap().entries.map((e) => _buildHistoryItem(e.value, e.key)).toList(),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, String subtitle) {
    return Row(
      // Baselines, not boxes: the title is 16px and the count 13px, and
      // centring two different sizes against each other left the smaller one
      // floating. Expanded on both so neither can push the other off a
      // narrow screen once the system font size is turned up.
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Page ink: these headings sit between cards, on the ground, not
        // inside one. "Today's Schedule" went white-on-mint without this.
        Expanded(
          child: Text(title,
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.pageText)),
        ),
        const SizedBox(width: 10),
        Text(subtitle,
            style: TextStyle(fontSize: 13, color: AppColors.pageTextMuted)),
      ],
    );
  }

  /// "03:50" as "3:50 AM", with the day when the dose has rolled over.
  String _when(dynamic s) {
    final raw = (s['scheduled_time'] ?? '').toString();
    final parts = raw.split(':');
    var time = raw;
    if (parts.length >= 2) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h != null && m != null) {
        final suffix = h < 12 ? 'AM' : 'PM';
        final h12 = h % 12 == 0 ? 12 : h % 12;
        time = '$h12:${m.toString().padLeft(2, '0')} $suffix';
      }
    }
    return s['is_next_day'] == true ? '$time\nTomorrow' : time;
  }

  /// One dose in Today's Schedule, as TWO rows.
  ///
  /// It was one: time, name and dose, a status pill and a Taken button, all
  /// competing on a 360dp phone. The pill and the button take their natural
  /// width first, so the Expanded in the middle got whatever was left --
  /// which with "Camera was off" beside "Taken" was a few pixels, and
  /// "panadol 100 mg" wrapped to ONE CHARACTER PER LINE. Widening the
  /// column or shrinking the font only moves where that happens.
  ///
  /// Identity above, state below. Each row then has the whole width.
  Widget _buildScheduleItem(dynamic s, int index) {
    final status = s['status'] ?? 'scheduled';
    final showAction = ['camera_off', 'missed', 'scheduled', 'needs_verification'].contains(status);
    return Container(
      decoration: BoxDecoration(
        border: index < _schedule.length - 1
            ? Border(bottom: BorderSide(color: AppColors.borderLight))
            : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 76,
                child: Text(_when(s),
                    style: TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s['medication_name'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            height: 1.35)),
                    Text(s['dosage'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13,
                            height: 1.35,
                            color: AppColors.textMuted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // State, indented to line up under the medicine's name.
          Padding(
            padding: const EdgeInsets.only(left: 88),
            child: Row(
              children: [
                _statusBadge(status),
                if (showAction) ...[
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () => _markAsTaken(s),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFFD1FAE5),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFF059669)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.check_circle_outline, size: 14, color: Color(0xFF059669)),
                          SizedBox(width: 4),
                          Text('Taken',
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF059669))),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryItem(dynamic h, int index) {
    final status = h['status'] ?? 'scheduled';
    final confidence = h['confidence_score'];
    final showAction = ['camera_off', 'missed'].contains(status);
    return Container(
      decoration: BoxDecoration(
        border: index < _history.length - 1 ? Border(bottom: BorderSide(color: AppColors.borderLight)) : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                h['medication_name'] ?? (h['medication_id'] is Map ? h['medication_id']['name'] : null) ?? '—',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              Text(_formatTime(h['scheduled_time'] ?? h['createdAt']), style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
            ]),
          ),
          if (confidence != null)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Text('${((confidence as num) * 100).toStringAsFixed(0)}%', style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
            ),
          _statusBadge(status),
          if (showAction) ...[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => _markAsTaken(h, isHistory: true),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  // The web dashboard's Taken button: #D1FAE5 fill with a
                  // #059669 edge and ink. A 10% wash of --success inside a
                  // --success border was two near-invisible greens on teal.
                  color: const Color(0xFFD1FAE5),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF059669)),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.check_circle_outline, size: 14, color: Color(0xFF059669)),
                    SizedBox(width: 4),
                    Text('Taken', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFF059669))),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// A status pill, matching the web's .badge set.
  ///
  /// Three things were wrong on a teal card. The fill was
  /// `colour.withValues(alpha: 0.1)` -- a 10% wash barely a shade from the
  /// surface. The ink was the mid-tone FILL colour rather than the dark
  /// *Text ink meant to pair with a tint. And the label was .toUpperCase(),
  /// which turned "camera_off" into "CAMERA OFF" and wrapped inside the
  /// pill: the distorted text in Today's Schedule.
  Widget _statusBadge(String status) {
    // Sentence case, and the web's wording, so the two read the same.
    const labels = {
      'taken': 'Taken',
      'missed': 'Missed',
      'camera_off': 'Camera was off',
      'snoozed': 'Snoozed',
      'scheduled': 'Scheduled',
      'needs_verification': 'Needs check',
    };
    // Pale fill, dark ink -- the pairing every other tint in the app uses.
    const fills = {
      'taken': Color(0xFFD1FAE5),
      'missed': Color(0xFFFEE2E2),
      'snoozed': Color(0xFFFEF3C7),
      'needs_verification': Color(0xFFFEF3C7),
    };
    const inks = {
      'taken': Color(0xFF065F46),
      'missed': Color(0xFF7F1D1D),
      'snoozed': Color(0xFF4E3304),
      'needs_verification': Color(0xFF4E3304),
    };
    final fill = fills[status] ?? const Color(0xFFE8F4F1);
    final ink = inks[status] ?? const Color(0xFF15423E);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        labels[status] ?? status.replaceAll('_', ' '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ink),
      ),
    );
  }

  Widget _emptyState(String title, String desc, IconData icon) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
      child: Column(children: [
        Icon(icon, size: 40, color: AppColors.textMuted),
        const SizedBox(height: 10),
        Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
        const SizedBox(height: 4),
        Text(desc, style: TextStyle(fontSize: 13, color: AppColors.textMuted), textAlign: TextAlign.center),
      ]),
    );
  }

  String _formatTime(String? raw) {
    if (raw == null) return '—';
    try { return DateTime.parse(raw).toLocal().toString().substring(0, 16); } catch (_) { return raw; }
  }
}
