import 'dart:async';
import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import '../../services/api_service.dart';
import '../../services/notification_service.dart';

class MedicationScreen extends StatefulWidget {
  const MedicationScreen({super.key});

  @override
  State<MedicationScreen> createState() => MedicationScreenState();
}

class MedicationScreenState extends State<MedicationScreen> with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  List<dynamic> _schedule = [];
  List<dynamic> _medications = [];
  List<dynamic> _history = [];
  bool _loading = true;

  bool get _isElderly => ApiService.userRole == 'elderly';
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _loadData();
    _refreshTimer = Timer.periodic(const Duration(seconds: 10), (_) => _loadData());
  }

  /// Called by MainShell when user switches to this tab
  void reload() {
    _loadData();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    try {
      final results = await Future.wait([
        ApiService.getSchedule(),
        ApiService.getMedications(),
        ApiService.getDoseHistory(limit: 30),
      ]);
      if (mounted) {
        setState(() {
          _schedule = results[0];
          _medications = results[1];
          _history = results[2];
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // A title. Hosted as a tab there is no AppBar to carry one, so this
        // screen opened straight onto Today / All Meds / History with
        // nothing saying what you were looking at.
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Medication',
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppColors.pageText)),
                const SizedBox(height: 2),
                Text('Your doses, and what the camera saw',
                    style: TextStyle(fontSize: 13, color: AppColors.pageTextMuted)),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
        // A segmented control, inset from the page.
        //
        // This was a full-bleed TabBar filled with --surface, directly under
        // an AppBar that is ALSO --surface: one unbroken slab of the same
        // teal from the status bar down, with an underline somewhere in it.
        // A floating strip of pills separates the two, shows which tab is
        // on without relying on a 3px line, and matches the Live feed's
        // filters and the bottom bar -- the same control in three places.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Container(
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: AnimatedBuilder(
              animation: _tabCtrl,
              builder: (context, _) => Row(
                children: [
                  _medSegment(0, Icons.today_outlined, 'Today'),
                  _medSegment(1, Icons.medication_outlined, 'All Meds'),
                  _medSegment(2, Icons.history, 'History'),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabCtrl,
            children: [
              _buildTodayTab(),
              _buildAllMedsTab(),
              _buildHistoryTab(),
            ],
          ),
        ),
      ],
    );
  }

  // ─── TODAY TAB ──────────────────────────────────────────────────────────

  Widget _buildTodayTab() {
    if (_loading) return const Center(child: CircularProgressIndicator());

    // No medications exist at all
    if (_medications.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.medication_outlined, size: 56, color: AppColors.textMuted),
            const SizedBox(height: 12),
            Text('No medications added yet',
                style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('Go to the "Add Medicine" tab to add your medications',
                style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
          ],
        ),
      );
    }

    // Medications exist but none scheduled today
    if (_schedule.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.event_available, size: 56, color: AppColors.success),
            const SizedBox(height: 12),
            Text('No medicines scheduled for today',
                style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
          ],
        ),
      );
    }

    // Separate by status groups
    final pending = _schedule.where((d) {
      final s = d['status'] ?? 'scheduled';
      return s == 'scheduled' || s == 'pending' || s == 'snoozed';
    }).toList();

    final needsAttention = _schedule.where((d) {
      final s = d['status'] ?? '';
      return s == 'needs_verification' || s == 'missed';
    }).toList();

    final completed = _schedule.where((d) {
      final s = d['status'] ?? '';
      return s == 'taken';
    }).toList();

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Items needing attention first
          if (needsAttention.isNotEmpty) ...[
            _sectionHeader('Needs Attention', Icons.warning_amber, AppColors.warning),
            const SizedBox(height: 8),
            ...needsAttention.map((dose) => _doseCard(dose as Map<String, dynamic>)),
            const SizedBox(height: 16),
          ],

          // Upcoming scheduled doses
          if (pending.isNotEmpty) ...[
            _sectionHeader('Upcoming', Icons.schedule, AppColors.primary),
            const SizedBox(height: 8),
            ...pending.map((dose) => _doseCard(dose as Map<String, dynamic>)),
            const SizedBox(height: 16),
          ],

          // Completed doses
          if (completed.isNotEmpty) ...[
            _sectionHeader('Completed', Icons.check_circle_outline, AppColors.success),
            const SizedBox(height: 8),
            ...completed.map((dose) => _doseCard(dose as Map<String, dynamic>)),
            const SizedBox(height: 16),
          ],

          // If nothing is pending or needing attention, show completion
          if (pending.isEmpty && needsAttention.isEmpty) ...[
            const SizedBox(height: 24),
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                decoration: BoxDecoration(
                  color: AppColors.success.withAlpha(20),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.success.withAlpha(40)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.check_circle, color: AppColors.success, size: 20),
                    const SizedBox(width: 10),
                    Text('All medicines handled for today',
                        style: TextStyle(color: AppColors.success, fontWeight: FontWeight.w600, fontSize: 13)),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, IconData icon, Color color) {
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Text(title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: color)),
      ],
    );
  }

  /// "500 mg - 3:50 AM", with the day when it is not today's.
  String _doseWhen(Map<String, dynamic> dose) {
    final dosage = (dose['dosage'] ?? '').toString();
    final raw = (dose['scheduled_time'] ?? '').toString();
    final time = _clock(raw);
    final nextDay = dose['is_next_day'] == true;
    final when = nextDay ? 'Tomorrow, $time' : time;
    return dosage.isEmpty ? when : '$dosage • $when';
  }

  /// "03:50" as "3:50 AM". The API speaks 24-hour; this audience does not.
  String _clock(String hhmm) {
    final parts = hhmm.split(':');
    if (parts.length < 2) return hhmm;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return hhmm;
    final suffix = h < 12 ? 'AM' : 'PM';
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${m.toString().padLeft(2, '0')} $suffix';
  }

  Widget _doseCard(Map<String, dynamic> dose) {
    final status = dose['status'] ?? 'scheduled';
    Color statusColor;
    IconData statusIcon;
    switch (status) {
      case 'taken':   statusColor = AppColors.success; statusIcon = Icons.check_circle; break;
      case 'missed':  statusColor = AppColors.danger; statusIcon = Icons.cancel; break;
      case 'snoozed': statusColor = AppColors.warning; statusIcon = Icons.snooze; break;
      case 'camera_off': statusColor = const Color(0xFF6B7280); statusIcon = Icons.videocam_off; break;
      default:        statusColor = AppColors.primary; statusIcon = Icons.schedule; break;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: statusColor.withAlpha(25),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.medication, color: statusColor, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(dose['medication_name'] ?? dose['name'] ?? 'Medication',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                  const SizedBox(height: 3),
                  // "500 mg - 3:50 AM" or "500 mg - Tomorrow, 3:50 AM".
                  //
                  // The day matters. A slot whose time passed today rolls to
                  // tomorrow (see /schedule/today), and without saying so a
                  // 3:50 AM row read as something due now when it is due in
                  // seven hours' time.
                  Text(_doseWhen(dose),
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
                ],
              ),
            ),
            if (status == 'needs_verification')
              _isElderly
                // Elderly: caregiver decides
                ? Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: AppColors.warning.withAlpha(25), borderRadius: BorderRadius.circular(10)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.hourglass_top, size: 14, color: AppColors.warning),
                        const SizedBox(width: 4),
                        Text('AWAITING CAREGIVER', style: TextStyle(color: AppColors.warning, fontSize: 13, fontWeight: FontWeight.w800)),
                      ],
                    ),
                  )
                // Normal user: self-manage when auto-verification fails
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _actionBtn(Icons.check, AppColors.success, () => _logDose(dose, 'taken')),
                      const SizedBox(width: 6),
                      _actionBtn(Icons.refresh, AppColors.warning, () => _logDose(dose, 'scheduled')),
                    ],
                  )
            else if (status == 'scheduled' || status == 'pending' || status == 'snoozed')
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_isElderly) ...[
                    _actionBtn(Icons.check, AppColors.success, () => _logDose(dose, 'taken')),
                    const SizedBox(width: 6),
                  ],
                  _actionBtn(Icons.snooze, AppColors.warning, () async {
                    try {
                      final logId = dose['_id'] ?? dose['id'];
                      if (logId != null) {
                        await ApiService.snoozeLog(logId.toString(), minutes: 10);
                        _loadData();
                      }
                    } catch (_) {
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Failed to snooze')));
                    }
                  }),
                ],
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: statusColor.withAlpha(25), borderRadius: BorderRadius.circular(10)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(statusIcon, size: 14, color: statusColor),
                    const SizedBox(width: 4),
                    Text(status.replaceAll('_', ' ').toUpperCase(), style: TextStyle(color: statusColor, fontSize: 13, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _actionBtn(IconData icon, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(8),
        // A pale fill with the dark glyph on it. `color.withAlpha(25)` was
        // a 10% wash: on a teal card the button had no edge at all.
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(235),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color),
        ),
        child: Icon(icon, size: 18, color: color),
      ),
    );
  }

  Future<void> _logDose(Map<String, dynamic> dose, String status) async {
    try {
      if (dose['log_id'] != null) {
        await ApiService.updateLog(dose['log_id'], status, notes: 'Manually verified');
      } else {
        // Must pass ISO format date string for today with the scheduled time. 
        // Fortunately getSchedule returns 'scheduled_time' like "08:00". Let's convert to ISO today String
        final timeParts = (dose['scheduled_time'] as String).split(':');
        final now = DateTime.now();
        final dt = DateTime(now.year, now.month, now.day, int.parse(timeParts[0]), int.parse(timeParts[1]));
        
        await ApiService.recordDose(
          dose['medication_id'] ?? dose['_id'], 
          status,
          dt.toIso8601String()
        );
      }
      _loadData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Dose marked as $status'), backgroundColor: AppColors.primary),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e'), backgroundColor: AppColors.danger),
        );
      }
    }
  }

  // ─── ADD MEDICINE TAB (was "All Meds") ─────────────────────────────────

  Widget _buildAllMedsTab() {
    if (_loading) return const Center(child: CircularProgressIndicator());

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Add new medication button — always at top
          Card(
            color: AppColors.primaryLight,
            margin: const EdgeInsets.only(bottom: 16),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _showAddEditMedDialog(),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: AppColors.primary.withAlpha(30), borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Icons.add, color: AppColors.primary, size: 22),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // This card sits on AppColors.primaryLight, whose
                          // paired ink is primaryText. The default text colour
                          // (textPrimary) is white here and vanished on the
                          // pale card in the light theme.
                          Text('Add New Medicine', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.primaryText)),
                          const SizedBox(height: 2),
                          Text('Set name, dosage, times & frequency', style: TextStyle(color: AppColors.primaryText, fontSize: 13)),
                        ],
                      ),
                    ),
                    Icon(Icons.arrow_forward_ios, size: 14, color: AppColors.primaryText),
                  ],
                ),
              ),
            ),
          ),

          // Existing medications
          if (_medications.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 40),
                child: Column(
                  children: [
                    Icon(Icons.medication_liquid, size: 56, color: AppColors.textMuted),
                    const SizedBox(height: 12),
                    Text('No medicines added yet', style: TextStyle(color: AppColors.textSecondary)),
                    const SizedBox(height: 4),
                    Text('Tap the button above to add your first medicine',
                        style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
                  ],
                ),
              ),
            )
          else ...[
            _sectionHeader('Your Medicines', Icons.medication, AppColors.textSecondary),
            const SizedBox(height: 8),
            ..._medications.map((med) {
              final timesRaw = med['scheduled_times'] as List<dynamic>? ?? [];
              final timesStr = timesRaw.join(', ');
              final freq = (med['frequency'] ?? 'daily').toString().replaceAll('_', ' ');

              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _showAddEditMedDialog(existingMed: med),
                  onLongPress: () => _confirmDeleteMed(med),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(10)),
                          child: const Icon(Icons.medication, color: AppColors.primary, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(med['name'] ?? med['medication_name'] ?? '',
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                              const SizedBox(height: 3),
                              Text('${med['dosage'] ?? ''} • $freq',
                                  style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
                              if (timesStr.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text('⏰ $timesStr',
                                    style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
                              ],
                            ],
                          ),
                        ),
                        Icon(Icons.edit_outlined, color: AppColors.textMuted, size: 18),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  // ─── DELETE ─────────────────────────────────────────────────────────────

  Future<void> _confirmDeleteMed(Map<String, dynamic> med) async {
    final medName = med['medication_name'] ?? med['name'] ?? 'Medication';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Medication'),
        content: Text('Remove "$medName"? This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        await ApiService.deleteMedication(med['medication_id'] ?? med['_id'] ?? med['id'] ?? '');
        _loadData();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$medName removed'), backgroundColor: AppColors.success),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.danger),
          );
        }
      }
    }
  }

  // ─── ADD / EDIT DIALOG ─────────────────────────────────────────────────

  void _showAddEditMedDialog({Map<String, dynamic>? existingMed}) {
    final isEdit = existingMed != null;
    final nameCtrl = TextEditingController(
      text: isEdit ? (existingMed['medication_name'] ?? existingMed['name'] ?? '') : '',
    );
    final dosageCtrl = TextEditingController(text: isEdit ? existingMed['dosage'] ?? '' : '');
    final instrCtrl = TextEditingController(text: isEdit ? existingMed['instructions'] ?? '' : '');
    final times = <TimeOfDay>[];
    String frequency = isEdit ? (existingMed['frequency'] ?? 'daily') : 'daily';
    List<int> selectedDays = [];

    // Parse existing scheduled times
    if (isEdit) {
      final timesArray = existingMed['scheduled_times'] as List<dynamic>?;
      if (timesArray != null && timesArray.isNotEmpty) {
        for (final t in timesArray) {
          final parts = t.toString().split(':');
          if (parts.length >= 2) {
            times.add(TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1])));
          }
        }
      } else if (existingMed['scheduled_time'] != null) {
        final parts = existingMed['scheduled_time'].toString().split(':');
        if (parts.length >= 2) {
          times.add(TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1])));
        }
      }
      if (existingMed['days_of_week'] != null) {
        selectedDays = List<int>.from(existingMed['days_of_week']);
      }
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(24, 24, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(isEdit ? 'Edit Medicine' : 'Add Medicine',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 20),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Medicine Name', hintText: 'e.g. Paracetamol')),
                const SizedBox(height: 12),
                TextField(controller: dosageCtrl, decoration: const InputDecoration(labelText: 'Dosage', hintText: 'e.g. 500mg')),
                const SizedBox(height: 12),
                TextField(controller: instrCtrl, decoration: const InputDecoration(labelText: 'Instructions (optional)', hintText: 'e.g. Take after meals')),
                const SizedBox(height: 16),

                // Frequency
                const Text('Frequency', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: ['daily', 'weekly', 'as_needed'].map((f) =>
                    ChoiceChip(
                      showCheckmark: false,
                      label: Text(f.replaceAll('_', ' ').toUpperCase(), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                        color: frequency == f ? Colors.white : AppColors.textSecondary)),
                      selected: frequency == f,
                      onSelected: (_) => setSheetState(() => frequency = f),
                      selectedColor: AppColors.primary,
                      backgroundColor: AppColors.borderLight,
                      side: BorderSide.none,
                      visualDensity: VisualDensity.compact,
                    ),
                  ).toList(),
                ),
                const SizedBox(height: 16),

                // Weekly day picker
                if (frequency == 'weekly') ...[
                  const Text('Days of Week', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    children: [
                      {'label': 'Mon', 'value': 0}, {'label': 'Tue', 'value': 1},
                      {'label': 'Wed', 'value': 2}, {'label': 'Thu', 'value': 3},
                      {'label': 'Fri', 'value': 4}, {'label': 'Sat', 'value': 5},
                      {'label': 'Sun', 'value': 6},
                    ].map((d) => FilterChip(
                      label: Text(d['label'] as String, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
                        color: selectedDays.contains(d['value']) ? Colors.white : AppColors.textSecondary)),
                      selected: selectedDays.contains(d['value']),
                      onSelected: (sel) => setSheetState(() {
                        if (sel) selectedDays.add(d['value'] as int);
                        else selectedDays.remove(d['value']);
                      }),
                      selectedColor: AppColors.primary,
                      backgroundColor: AppColors.borderLight,
                      side: BorderSide.none,
                      visualDensity: VisualDensity.compact,
                      checkmarkColor: Colors.white,
                    )).toList(),
                  ),
                  const SizedBox(height: 16),
                ],

                // Scheduled times
                Row(
                  children: [
                    const Expanded(child: Text('Scheduled Times', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                    TextButton.icon(
                      onPressed: () async {
                        final picked = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay.now(),
                          builder: (context, child) => MediaQuery(
                            data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: false),
                            child: child!,
                          ),
                        );
                        if (picked != null) setSheetState(() => times.add(picked));
                      },
                      icon: const Icon(Icons.add_alarm, size: 18),
                      label: const Text('Add Time', style: TextStyle(fontSize: 13)),
                    ),
                  ],
                ),
                if (times.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text('Tap "Add Time" to set when to take this medicine',
                        style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
                  )
                else
                  Wrap(
                    spacing: 8, runSpacing: 8,
                    children: times.asMap().entries.map((e) {
                      final t = e.value;
                      final label = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
                      return Chip(
                        label: Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                        avatar: const Icon(Icons.access_time, size: 16),
                        deleteIcon: const Icon(Icons.close, size: 16),
                        onDeleted: () => setSheetState(() => times.removeAt(e.key)),
                        backgroundColor: AppColors.primaryLight,
                        side: BorderSide.none,
                      );
                    }).toList(),
                  ),
                const SizedBox(height: 20),

                // Save / Delete buttons
                Row(
                  children: [
                    if (isEdit) ...[
                      Expanded(
                        flex: 1,
                        child: OutlinedButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _confirmDeleteMed(existingMed);
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.danger,
                            side: BorderSide(color: AppColors.danger.withAlpha(100)),
                          ),
                          child: const Text('Delete'),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed: (nameCtrl.text.isEmpty || dosageCtrl.text.isEmpty || times.isEmpty) ? null : () async {
                          final timeStrings = times.map((t) =>
                            '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}'
                          ).toList();
                          try {
                            if (isEdit) {
                              final medId = existingMed['medication_id'] ?? existingMed['_id'] ?? existingMed['id'] ?? '';
                              await ApiService.updateMedication(
                                id: medId,
                                name: nameCtrl.text.trim(),
                                dosage: dosageCtrl.text.trim(),
                                scheduledTimes: timeStrings,
                                frequency: frequency,
                                instructions: instrCtrl.text.trim().isEmpty ? null : instrCtrl.text.trim(),
                                daysOfWeek: frequency == 'weekly' ? selectedDays : null,
                              );
                            } else {
                              await ApiService.createMedication(
                                name: nameCtrl.text.trim(),
                                dosage: dosageCtrl.text.trim(),
                                scheduledTimes: timeStrings,
                                frequency: frequency,
                                instructions: instrCtrl.text.trim().isEmpty ? null : instrCtrl.text.trim(),
                                daysOfWeek: frequency == 'weekly' ? selectedDays : null,
                              );
                              await NotificationService.scheduleMedicationTimes(
                                medicationName: nameCtrl.text.trim(),
                                dosage: dosageCtrl.text.trim(),
                                times: times,
                              );
                            }
                            Navigator.pop(ctx);
                            _loadData();
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(isEdit ? '${nameCtrl.text} updated!' : '${nameCtrl.text} added!'),
                                  backgroundColor: AppColors.success,
                                ),
                              );
                            }
                          } catch (e) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.danger),
                            );
                          }
                        },
                        child: Text(isEdit ? 'Save Changes' : 'Add Medicine'),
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

  // ─── HISTORY TAB ───────────────────────────────────────────────────────


  /// A status pill, matching the caregiver screen and the web's .badge set.
  ///
  /// The old one was `colour.withAlpha(25)` -- a 10% wash barely a shade
  /// from the teal card -- with the mid-tone FILL colour as ink and the
  /// label in capitals. On screen that read as a grey ghost of a word.
  /// Pale fill, dark ink, sentence case, one line.
  Widget _historyBadge(String status) {
    const labels = {
      'taken': 'Taken',
      'missed': 'Missed',
      'camera_off': 'Camera was off',
      'snoozed': 'Snoozed',
      'scheduled': 'Scheduled',
      'needs_verification': 'Awaiting caregiver',
    };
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
    const marks = {
      'taken': Icons.check_circle,
      'missed': Icons.cancel,
      'camera_off': Icons.videocam_off,
      'snoozed': Icons.snooze,
      'needs_verification': Icons.hourglass_bottom,
    };
    final fill = fills[status] ?? const Color(0xFFE8F4F1);
    final ink = inks[status] ?? const Color(0xFF15423E);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The marker the history was missing: taken and missed now say so
          // with a glyph as well as a word.
          Icon(marks[status] ?? Icons.circle_outlined, size: 13, color: ink),
          const SizedBox(width: 4),
          Text(
            labels[status] ?? status.replaceAll('_', ' '),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: ink, fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  /// One pill in the medication strip.
  Widget _medSegment(int index, IconData icon, String label) {
    final active = _tabCtrl.index == index;
    return Expanded(
      child: Semantics(
        selected: active,
        button: true,
        label: label,
        child: InkWell(
          onTap: () => _tabCtrl.animateTo(index),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              // A darkened well, not a lighter one: the strip is already
              // --surface, so a --surface pill would be invisible on it.
              color: active ? Colors.black.withAlpha(46) : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: active ? Colors.white.withAlpha(56) : Colors.transparent,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon,
                    size: 17,
                    color: active ? Colors.white : Colors.white.withAlpha(168)),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                        color: active ? Colors.white : Colors.white.withAlpha(168),
                      )),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHistoryTab() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_history.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.history, size: 56, color: AppColors.textMuted),
            const SizedBox(height: 12),
            Text('No history yet', style: TextStyle(color: AppColors.textSecondary)),
            const SizedBox(height: 4),
            Text('Taken and missed doses will appear here',
                style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: _history.length,
        itemBuilder: (ctx, i) {
          final h = _history[i] as Map<String, dynamic>;
          final status = h['status'] ?? 'unknown';
          Color color;
          IconData icon;
          switch (status) {
            case 'taken':   color = AppColors.success; icon = Icons.check_circle; break;
            case 'missed':  color = AppColors.danger; icon = Icons.cancel; break;
            case 'snoozed': color = AppColors.warning; icon = Icons.snooze; break;
            case 'camera_off': color = const Color(0xFF6B7280); icon = Icons.videocam_off; break;
            default:        color = AppColors.textMuted; icon = Icons.circle_outlined; break;
          }

          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: color.withAlpha(25), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color, size: 18),
              ),
              title: Text(
                h['medication_name'] ?? h['medication_id']?['name'] ?? 'Medication',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              subtitle: Text(
                _formatDate(h['scheduled_time'] ?? h['createdAt'] ?? ''),
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
              // Confirm by hand, for any dose the camera could not settle.
              //
              // The gate was `status == 'needs_verification'`, which is the
              // one status this history almost never holds: a camera that
              // was off produces 'camera_off', and a window that closed
              // unseen produces 'missed'. So a normal user looking at a
              // column of "Camera was off" had nothing to press, which is
              // exactly the case the manual route exists for. Any
              // unconfirmed dose now carries it.
              trailing: (!_isElderly &&
                      const ['needs_verification', 'camera_off', 'missed', 'scheduled']
                          .contains(status))
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _actionBtn(Icons.check, const Color(0xFF059669),
                            () => _logDose({'log_id': h['_id']}, 'taken')),
                        const SizedBox(width: 6),
                        _actionBtn(Icons.close, const Color(0xFFB91C1C),
                            () => _logDose({'log_id': h['_id']}, 'missed')),
                      ],
                    )
                  : _historyBadge(status),
            ),
          );
        },
      ),
    );
  }

  String _formatDate(String isoDate) {
    try {
      if (!isoDate.endsWith('Z') && isoDate.length >= 10) {
        isoDate = isoDate + 'Z';
      }
      final dt = DateTime.parse(isoDate).toLocal();
      return '${dt.day}/${dt.month}/${dt.year} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return isoDate;
    }
  }
}
