import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../theme/app_theme.dart';

import '../../services/selected_user_service.dart';

class KeyframeAuditScreen extends StatefulWidget {
  const KeyframeAuditScreen({super.key, this.embedded = false});

  /// Hosted as a tab, under the shell's own AppBar.
  final bool embedded;

  @override
  State<KeyframeAuditScreen> createState() => _KeyframeAuditScreenState();
}

class _KeyframeAuditScreenState extends State<KeyframeAuditScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  bool _loading = true;
  List<dynamic> _evidence = [];
  List<dynamic> _keyframes = [];
  List<dynamic> _unknownFaces = [];
  String? _expandedEventId;

  void _onSelectedUserChanged() {
    _loadData();
  }

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    SelectedUserService().addListener(_onSelectedUserChanged);
    _loadData();
  }

  @override
  void dispose() {
    SelectedUserService().removeListener(_onSelectedUserChanged);
    _tabCtrl.dispose();
    super.dispose();
  }

  String? get _selectedUser => SelectedUserService().selectedUser?['_id'];

  Future<void> _loadData() async {
    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        ApiService.getMedicationFrames(limit: 100, userId: _selectedUser),
        ApiService.getKeyframes(limit: 100, userId: _selectedUser),
        // The other two calls on this screen were already scoped; this one
        // was not, so the unnamed faces belonged to the first person the
        // caregiver monitors while everything above them belonged to the
        // person actually selected.
        ApiService.getEventLogKeyframes(
            type: 'unknown_face', limit: 40, userId: _selectedUser),
      ]);
      if (mounted) {
        setState(() {
          _evidence = results[0];
          _keyframes = results[1];
          _unknownFaces = results[2];
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }



  List<Map<String, dynamic>> _groupedEvents() {
    if (_evidence.isEmpty) return [];

    // Clone and sort items by timestamp descending
    final items = List<Map<String, dynamic>>.from(
      _evidence.map((e) => Map<String, dynamic>.from(e as Map)),
    )..sort((a, b) {
      final tA = DateTime.tryParse(a['detected_at'] ?? a['saved_at'] ?? '') ?? DateTime(1970);
      final tB = DateTime.tryParse(b['detected_at'] ?? b['saved_at'] ?? '') ?? DateTime(1970);
      return tB.compareTo(tA);
    });

    final List<Map<String, dynamic>> grouped = [];

    for (final item in items) {
      final itemTime = DateTime.tryParse(item['detected_at'] ?? item['saved_at'] ?? '') ?? DateTime(1970);
      final medName = item['medication_name'] ?? 'Unknown';
      final userId = item['user_id'] ?? '';

      // Find an existing group within 30 seconds with the same medication & user
      bool added = false;
      for (final g in grouped) {
        final gTime = g['time'] as DateTime;
        final gMed = g['medication'] as String;
        final gUser = g['user_id'] as String;

        if (gMed == medName && (userId.isEmpty || gUser.isEmpty || gUser == userId) &&
            gTime.difference(itemTime).abs().inSeconds <= 30) {
          (g['frames'] as List<Map<String, dynamic>>).add(item);
          added = true;
          break;
        }
      }

      if (!added) {
        grouped.add({
          'time': itemTime,
          'timestamp': item['detected_at'] ?? item['saved_at'] ?? 'unknown',
          'medication': medName,
          'user_id': userId,
          'confidence': item['detection_confidence'] ?? item['phase_score'] ?? 0.0,
          'status': item['detection_status'] ?? 'unknown',
          'frames': [item],
        });
      }
    }

    // Sort frames within each group by phase order: P1 (pill in hand), P2 (hand to mouth), P3 (hand empty)
    for (final g in grouped) {
      final frames = g['frames'] as List<Map<String, dynamic>>;
      frames.sort((a, b) {
        final orderA = a['phase_order'] as int? ??
            (a['phase_role'] == 'phase1_pill_visible'
                ? 1
                : a['phase_role'] == 'phase2_grip_motion'
                    ? 2
                    : 3);
        final orderB = b['phase_order'] as int? ??
            (b['phase_role'] == 'phase1_pill_visible'
                ? 1
                : b['phase_role'] == 'phase2_grip_motion'
                    ? 2
                    : 3);
        return orderA.compareTo(orderB);
      });
      if (frames.isNotEmpty) {
        g['confidence'] = frames.first['detection_confidence'] ?? g['confidence'];
        g['status'] = frames.first['detection_status'] ?? g['status'];
      }
    }

    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,   // LocusGround paints the page
      appBar: AppBar(
        // Embedded, the bar keeps only its TabBar: Evidence / Keyframes /
        // Unknown faces is this screen's own structure, not chrome, so it
        // stays while the title and the back arrow go. toolbarHeight 0
        // collapses the row above it.
        toolbarHeight: widget.embedded ? 0 : kToolbarHeight,
        title: widget.embedded ? null : const Text('Keyframe Audit'),
        // The person picker that was here is gone -- see PersonSwitcherBar,
        // which is the one control for all of these screens now.
        // A segmented control, not a TabBar.
        //
        // The TabBar stacked a 22px icon over a label like "Unknown Faces
        // (0)" and did that three times across 360dp: about 120dp a tab for
        // a string that wants 110 at 13px, so every label sat on the edge of
        // ellipsis and the whole strip was two rows tall before any content
        // appeared. Underlined tabs also read as "more of this page", where
        // these three are three different things to look at.
        //
        // One row of pills instead. Short names, the count as a badge rather
        // than brackets in the label, and the selected pill filled -- which
        // survives greyscale where an underline in --primary does not.
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(60),
          child: AnimatedBuilder(
            animation: _tabCtrl,
            builder: (context, _) => Container(
              height: 60,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              alignment: Alignment.centerLeft,
              child: Row(
                children: [
                  _segment(0, Icons.shield_outlined, 'Evidence',
                      _evidence.isEmpty ? 0 : _groupedEvents().length),
                  const SizedBox(width: 8),
                  _segment(1, Icons.image_outlined, 'Frames', _keyframes.length),
                  const SizedBox(width: 8),
                  _segment(2, Icons.person_outline, 'Faces', _unknownFaces.length),
                ],
              ),
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadData,
              child: TabBarView(
                controller: _tabCtrl,
                children: [
                  _buildEvidenceTab(),
                  _buildKeyframesTab(),
                  _buildUnknownFacesTab(),
                ],
              ),
            ),
    );
  }

  /// One pill in the strip above: a glyph, a short name, and how many.
  Widget _segment(int index, IconData icon, String label, int count) {
    final active = _tabCtrl.index == index;
    return Expanded(
      child: Semantics(
        selected: active,
        button: true,
        label: '$label, $count',
        child: InkWell(
          onTap: () => _tabCtrl.animateTo(index),
          borderRadius: BorderRadius.circular(14),
          child: Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            // This strip lives in the AppBar, which is --surface. So the
            // selected pill cannot ALSO be --surface -- that was the same
            // colour as the bar behind it and showed nothing at all. A
            // darkened well, like the icon chips on a card.
            decoration: BoxDecoration(
              color: active ? Colors.black.withAlpha(46) : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: active ? Colors.white.withAlpha(56) : Colors.transparent,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // Dimmed WHITE when inactive, not the page's dark ink: the
                // bar behind this is teal, so a dark label is invisible on
                // it -- the same mistake as a page heading, inverted.
                Icon(icon,
                    size: 18,
                    color: active
                        ? Colors.white
                        : Colors.white.withAlpha(168)),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      color: active
                          ? Colors.white
                          : Colors.white.withAlpha(168),
                    ),
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 5),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: active
                          ? Colors.white.withAlpha(56)
                          : Colors.black.withAlpha(38),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Evidence Tab ──────────────────────────────────────────────────────

  Widget _buildEvidenceTab() {
    final events = _groupedEvents();
    if (events.isEmpty) {
      return _emptyState(
        'No evidence frames yet',
        'Evidence is captured when the AI detects medication intake.',
        Icons.shield_outlined,
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: events.length,
      itemBuilder: (ctx, i) => _eventCard(events[i]),
    );
  }

  Widget _eventCard(Map<String, dynamic> event) {
    final frames = event['frames'] as List<Map<String, dynamic>>;
    final ts = event['timestamp'] as String;
    final medication = event['medication'] as String;
    final confidence = ((event['confidence'] as num?) ?? 0).toDouble();
    final status = event['status'] as String;
    final isExpanded = _expandedEventId == ts;

    Color statusColor;
    String statusLabel;
    switch (status) {
      case 'taken':
        statusColor = AppColors.success;
        statusLabel = 'TAKEN';
        break;
      case 'needs_verification':
        statusColor = AppColors.warning;
        statusLabel = 'NEEDS REVIEW';
        break;
      default:
        statusColor = AppColors.textMuted;
        statusLabel = status.toUpperCase();
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: status == 'taken'
              ? AppColors.success.withAlpha(60)
              : status == 'needs_verification'
                  ? AppColors.warning.withAlpha(60)
                  : AppColors.border,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadow,
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          InkWell(
            onTap: () {
              setState(() {
                _expandedEventId = isExpanded ? null : ts;
              });
            },
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: status == 'taken'
                            ? [AppColors.success, AppColors.success.withAlpha(180)]
                            : [AppColors.warning, AppColors.warning.withAlpha(180)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${(confidence * 100).toStringAsFixed(0)}%',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          medication,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _formatTimestamp(ts),
                          style: TextStyle(
                            fontSize: 13,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: statusColor.withAlpha(20),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: statusColor.withAlpha(60)),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: statusColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    isExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    color: AppColors.textMuted,
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Row(
              children: frames.map((f) {
                final role = f['phase_role'] ?? '';
                final evId = f['evidence_id'] ?? f['id'] ?? f['keyframe_id'] ?? f['file']?.toString().replaceAll('.jpg', '') ?? '';
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: AspectRatio(
                            aspectRatio: 16 / 9,
                            child: evId.toString().isNotEmpty
                                ? Image.network(
                                    ApiService.medicationFrameImageUrl(evId.toString()),
                                    headers: ApiService.imageHeaders,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Container(
                                      color: AppColors.borderLight,
                                      child: const Icon(Icons.medication_outlined, size: 22, color: AppColors.primary),
                                    ),
                                  )
                                : Container(
                                    color: AppColors.borderLight,
                                    child: const Icon(Icons.medication_outlined, size: 22, color: AppColors.primary),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _phaseLabel(role),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _phaseColor(role),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          if (isExpanded) ...[
            Divider(height: 1, color: AppColors.borderLight),
            ...frames.map((f) => _expandedPhaseCard(f)),
          ],
        ],
      ),
    );
  }

  Widget _expandedPhaseCard(Map<String, dynamic> f) {
    final role = f['phase_role'] ?? '';
    final evId = f['evidence_id'] ?? f['id'] ?? f['keyframe_id'] ?? f['file']?.toString().replaceAll('.jpg', '') ?? '';
    final score = ((f['phase_score'] as num?) ?? 0).toDouble();

    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _phaseColor(role).withAlpha(20),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  _phaseLabel(role),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _phaseColor(role),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.borderLight,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Score: ${(score * 100).toStringAsFixed(0)}%',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: evId.toString().isNotEmpty
                ? Image.network(
                    ApiService.medicationFrameImageUrl(evId.toString()),
                    headers: ApiService.imageHeaders,
                    fit: BoxFit.contain,
                    height: 200,
                    width: double.infinity,
                    errorBuilder: (_, __, ___) => Container(
                      height: 200,
                      color: AppColors.borderLight,
                      alignment: Alignment.center,
                      child: const Text('Image unavailable'),
                    ),
                  )
                : Container(
                    height: 200,
                    color: AppColors.borderLight,
                    alignment: Alignment.center,
                    child: const Text('Image unavailable'),
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            'ID: ${evId.toString().length > 12 ? '${evId.toString().substring(0, 12)}...' : evId}',
            style: TextStyle(fontSize: 13, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }

  // ── Keyframes Tab ─────────────────────────────────────────────────────

  Widget _buildKeyframesTab() {
    if (_keyframes.isEmpty) {
      return _emptyState(
        'No keyframes captured yet',
        'Run the AI detection pipeline to capture keyframes.',
        Icons.image_outlined,
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _keyframes.length,
      itemBuilder: (ctx, i) {
        final kf = _keyframes[i] as Map<String, dynamic>;
        final kfId = kf['keyframe_id'] as String;
        final isOpen = _expandedEventId == 'kf_$kfId';

        final blurScore = (kf['blur_score'] as num?)?.toDouble() ?? 0.0;
        final motionScore = (kf['motion_score'] as num?)?.toDouble() ?? 0.0;
        final blurObj = _getBlurLabel(blurScore);
        final motionObj = _getMotionLabel(motionScore);

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              InkWell(
                onTap: () {
                  setState(() {
                    _expandedEventId = isOpen ? null : 'kf_$kfId';
                  });
                },
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: AppColors.borderLight,
                          borderRadius: BorderRadius.circular(10),
                          image: DecorationImage(
                            image: NetworkImage(
                              '${ApiService.baseUrl}/detection/keyframes/$kfId/image',
                              // The endpoint is authenticated. Every other
                              // image in this file sends these; this one did
                              // not, so the thumbnails came back 401 and
                              // rendered as empty grey boxes while the
                              // full-size view beside them worked.
                              headers: ApiService.imageHeaders,
                            ),
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              kf['saved_at'] != null
                                  ? DateTime.parse(kf['saved_at'])
                                      .toLocal()
                                      .toString()
                                      .substring(0, 16)
                                  : 'Unknown time',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${kf['width'] ?? 0}x${kf['height'] ?? 0}',
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        children: [
                          _metricPill(
                            'BLUR: ${blurObj['label']}',
                            blurObj['color'] as Color,
                          ),
                          const SizedBox(height: 4),
                          _metricPill(
                            'MOTION: ${motionObj['label']}',
                            motionObj['color'] as Color,
                          ),
                        ],
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        isOpen ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                        color: AppColors.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
              if (isOpen)
                Container(
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: AppColors.borderLight),
                    ),
                  ),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(
                          '${ApiService.baseUrl}/detection/keyframes/$kfId/image',
                          headers: ApiService.imageHeaders,
                          fit: BoxFit.contain,
                          height: 250,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'ID: ${kfId.substring(0, 8)}...',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          Text(
                            'Blur: ${blurScore.toStringAsFixed(1)}',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                            ),
                          ),
                          Text(
                            'Motion: ${motionScore.toStringAsFixed(1)}',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  // ── Unknown Faces Tab ──────────────────────────────────────────────────

  Widget _buildUnknownFacesTab() {
    if (_unknownFaces.isEmpty) {
      return _emptyState(
        'No unknown faces',
        'When the AI detects an unknown face, it will appear here for verification.',
        Icons.person_search_outlined,
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _unknownFaces.length,
      itemBuilder: (ctx, i) {
        final ev = _unknownFaces[i];
        final kfId = ev['keyframe_id'];
        final status = ev['verification_status'];

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (kfId != null)
                ClipRRect(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                  child: Image.network(
                    '${ApiService.baseUrl}/detection/keyframes/$kfId/image',
                    headers: ApiService.imageHeaders,
                    height: 200,
                    fit: BoxFit.cover,
                    errorBuilder: (c, e, s) => const SizedBox.shrink(),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Unknown Face Detected', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    const SizedBox(height: 4),
                    Text(_formatTimestamp(ev['timestamp'] ?? ''), style: TextStyle(color: AppColors.textMuted)),
                    const SizedBox(height: 12),

                    // What was said while nobody knew who this was. Kept and
                    // shown so the face can be named from the conversation, not
                    // the photo alone; it carries over to the relationship once
                    // the face is named.
                    _UnknownFaceConvo(
                      convo: (ev['details'] is Map) ? ev['details']['conversation'] : null,
                      eventId: ev['_id']?.toString() ?? '',
                    ),

                    if (status == 'pending') ...[
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
                              onPressed: () => _showNamePersonDialog(ev['_id']),
                              child: const Text('Name Person', style: TextStyle(color: Colors.white)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => _dismissFace(ev['_id']),
                              child: const Text('Dismiss'),
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(color: AppColors.borderLight, borderRadius: BorderRadius.circular(12)),
                            child: Text(status.toUpperCase(), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                          ),
                          if (ev['pending_notification'] == true && ApiService.userRole == 'caregiver')
                            Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: Text('Pending user acknowledgement', style: TextStyle(color: AppColors.warning, fontSize: 13)),
                            ),
                        ],
                      ),
                      if (ev['pending_notification'] == true && ApiService.userRole != 'caregiver') ...[
                        const SizedBox(height: 8),
                        ElevatedButton(
                          onPressed: () => _acknowledgeAction(ev['_id']),
                          child: const Text('Acknowledge Caregiver Action'),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showNamePersonDialog(String eventId) async {
    final nameCtrl = TextEditingController();
    final relCtrl = TextEditingController();

    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Name this Person'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g., John Doe'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: relCtrl,
              decoration: const InputDecoration(labelText: 'Relationship (Optional)', hintText: 'e.g., Son'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              if (nameCtrl.text.isEmpty) return;
              Navigator.pop(context); // Close name dialog
              await _submitFaceConfirm(eventId, nameCtrl.text, relCtrl.text, false, null);
            },
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
  }

  Future<void> _submitFaceConfirm(String eventId, String personName, String relationshipType, bool forceNew, String? mergeInto) async {
    try {
      final res = await ApiService.confirmFace(eventId, personName, relationshipType, forceNew: forceNew, mergeInto: mergeInto);
      
      if (res['statusCode'] == 200) {
        _loadData();
      } else if (res['statusCode'] == 409 && res['data']['duplicates'] != null) {
        final duplicates = res['data']['duplicates'] as List<dynamic>;
        if (mounted) _showDuplicateResolutionDialog(eventId, personName, relationshipType, duplicates);
      } else {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res['data']['error'] ?? 'Error')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Error confirming face')));
    }
  }

  Future<void> _showDuplicateResolutionDialog(String eventId, String personName, String relationshipType, List<dynamic> duplicates) async {
    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: AppColors.warning),
            const SizedBox(width: 8),
            const Expanded(child: Text('Duplicate Name Detected', style: TextStyle(fontSize: 18))),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'You already have ${duplicates.length} record(s) for "$personName". '
                'Are you confirming the same person from a different angle, or is this a new person who shares the same name?',
                style: const TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: duplicates.length,
                  itemBuilder: (ctx, i) {
                    final dup = duplicates[i];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        title: Text('Merge into ${dup['name']}'),
                        subtitle: Text('${dup['relationship_type'] ?? 'No relation'} | Added ${DateTime.parse(dup['createdAt']).toLocal().month}/${DateTime.parse(dup['createdAt']).toLocal().day}'),
                        onTap: () {
                          Navigator.pop(context);
                          _submitFaceConfirm(eventId, personName, relationshipType, false, dup['id']);
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.surface, foregroundColor: AppColors.textPrimary, side: BorderSide(color: AppColors.border)),
            onPressed: () {
              Navigator.pop(context);
              _submitFaceConfirm(eventId, personName, relationshipType, true, null);
            },
            child: const Text('Keep Separate (New Person)'),
          ),
        ],
      ),
    );
  }

  Future<void> _dismissFace(String eventId) async {
    try {
      final res = await ApiService.dismissFace(eventId);
      if (res['statusCode'] == 200) {
        _loadData();
      } else {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res['data']['error'] ?? 'Error')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Error dismissing face')));
    }
  }

  Future<void> _acknowledgeAction(String eventId) async {
    try {
      await ApiService.acknowledgeAction(eventId);
      _loadData();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Error acknowledging action')));
    }
  }


  // ── Helpers ────────────────────────────────────────────────────────────

  /// Nothing here yet, said in the app's own language.
  ///
  /// This was a grey glyph and two lines of text floating in the middle of
  /// an otherwise blank screen -- the same shape on all three tabs, with
  /// nothing to look at and nothing to do. Every other empty state in LOCUS
  /// is a card with a tinted disc, a sentence that says what is missing and
  /// a way to act on it; this is now that, plus a strip of placeholder frame
  /// slots so the tab reads as "a feed with no frames in it yet" rather than
  /// as a screen that failed to load.
  Widget _emptyState(String title, String subtitle, IconData icon) {
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 22),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.primaryLight,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.primary.withAlpha(51)),
                  ),
                  child: Icon(icon, size: 26, color: AppColors.primaryDark),
                ),
                const SizedBox(height: 16),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 18,
                      height: 1.3,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary),
                ),
                const SizedBox(height: 8),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 14,
                      height: 1.45),
                ),
                const SizedBox(height: 20),

                // The shape of what will fill this tab. Five 3:4 slots, the
                // proportions of the frames the camera stores, so the empty
                // state previews the layout instead of describing it.
                SizedBox(
                  height: 56,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(5, (i) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Container(
                          width: 42,
                          height: 56,
                          decoration: BoxDecoration(
                            color: AppColors.surface2,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: AppColors.border,
                              // The next frame in is solid; the rest fade,
                              // so the strip reads left to right as a queue.
                              width: i == 0 ? 1.4 : 1,
                            ),
                          ),
                          child: Opacity(
                            opacity: 1 - (i * 0.16),
                            child: Icon(Icons.image_outlined,
                                size: 16, color: AppColors.textMuted),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                const SizedBox(height: 18),
                TextButton.icon(
                  onPressed: _loadData,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Check again'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(25),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  String _phaseLabel(String role) {
    switch (role) {
      case 'phase1_pill_visible':
        return 'P1: PILL IN HAND';
      case 'phase2_grip_motion':
        return 'P2: HAND TO MOUTH';
      case 'phase3_pill_gone':
        return 'P3: HAND EMPTY';
      default:
        return role.toUpperCase();
    }
  }

  Color _phaseColor(String role) {
    switch (role) {
      case 'phase1_pill_visible':
        return AppColors.primary;
      case 'phase2_grip_motion':
        return AppColors.warning;
      case 'phase3_pill_gone':
        return AppColors.success;
      default:
        return AppColors.textMuted;
    }
  }

  Map<String, dynamic> _getBlurLabel(double score) {
    if (score >= 100) return {'label': 'Sharp', 'color': AppColors.success};
    if (score >= 50) return {'label': 'Soft', 'color': AppColors.warning};
    return {'label': 'Blurry', 'color': AppColors.danger};
  }

  Map<String, dynamic> _getMotionLabel(double score) {
    if (score >= 15) return {'label': 'High', 'color': AppColors.danger};
    if (score >= 5) return {'label': 'Medium', 'color': AppColors.warning};
    return {'label': 'Low', 'color': AppColors.textMuted};
  }

  String _formatTimestamp(String? raw) {
    if (raw == null) return '—';
    try {
      final dt = DateTime.parse(raw).toLocal();
      final now = DateTime.now();
      final diff = now.difference(dt);
      if (diff.inMinutes < 1) return 'Just now';
      if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
      if (diff.inHours < 24) return '${diff.inHours}h ago';
      return dt.toString().substring(0, 16);
    } catch (_) {
      return raw;
    }
  }
}

// Why a conversation has no summary yet. A blank where a summary should be
// makes a working conversation look broken, so each nothing says which it is.
const _noSummaryReason = {
  'collecting': 'Still listening — they are together now.',
  'pending': 'Heard. The summary is being written.',
  'skipped_silent': 'A face was seen, but nothing was audible.',
  'skipped_thin': 'Too little was said to summarise.',
  'skipped_unconfigured': 'No summariser is configured on this deployment.',
  'failed': 'This one could not be summarised.',
};

/// The conversation heard while this person was still unknown. Shown so a face
/// can be named from WHAT WAS SAID, not a photo alone. The summary is the
/// memory and stays; the verbatim words are asked for on purpose and expire on
/// the keyframe clock.
class _UnknownFaceConvo extends StatefulWidget {
  final Map<String, dynamic>? convo;
  final String eventId;
  const _UnknownFaceConvo({required this.convo, required this.eventId});

  @override
  State<_UnknownFaceConvo> createState() => _UnknownFaceConvoState();
}

class _UnknownFaceConvoState extends State<_UnknownFaceConvo> {
  String? _text;
  String _state = 'idle'; // idle | loading | open | gone

  Future<void> _show() async {
    if (_text != null) {
      setState(() => _state = 'open');
      return;
    }
    setState(() => _state = 'loading');
    final t = await ApiService.getConversationTranscript(widget.eventId);
    if (!mounted) return;
    setState(() {
      if (t != null) {
        _text = t;
        _state = 'open';
      } else {
        _state = 'gone'; // 410: the words aged out — ordinary, not a fault.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.convo;
    if (c == null) return const SizedBox.shrink();
    final summary = c['summary'] as String?;
    final status = c['summary_status'] as String?;
    final topics = c['topics'] as String?;
    final hasTranscript =
        c['transcript'] is String && (c['transcript'] as String).trim().isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (summary != null && summary.trim().isNotEmpty)
            Text(summary, style: const TextStyle(fontSize: 13.5, height: 1.4))
          else
            Text(
              _noSummaryReason[status] ?? 'No summary.',
              style: TextStyle(
                  fontSize: 13.5,
                  fontStyle: FontStyle.italic,
                  color: AppColors.textMuted),
            ),
          if (topics != null && topics.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(topics,
                  style: TextStyle(fontSize: 12.5, color: AppColors.textMuted)),
            ),
          if (hasTranscript && _state != 'open')
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: TextButton(
                onPressed: _state == 'loading' ? null : _show,
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                child: Text(_state == 'loading'
                    ? 'Fetching…'
                    : _state == 'gone'
                        ? 'The words have gone'
                        : 'Show what was heard'),
              ),
            ),
          if (_state == 'open' && _text != null)
            Container(
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: AppColors.borderLight,
                  borderRadius: BorderRadius.circular(8)),
              child: Text(_text!,
                  style: const TextStyle(
                      fontSize: 13, fontStyle: FontStyle.italic, height: 1.4)),
            ),
        ],
      ),
    );
  }
}
