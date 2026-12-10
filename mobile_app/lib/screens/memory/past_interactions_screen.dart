import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../theme/app_theme.dart';
import '../../services/api_service.dart';

/// One person's history: every time the camera recognised them, and what was
/// said.
///
/// This screen used to print "Social Interaction" and a timestamp on every
/// card. That is the event's type, not what happened -- it told the reader
/// nothing they did not already know from opening the screen. The substance of
/// a meeting is what was talked about, so the summary is the headline of each
/// entry now and the type is gone. Where there is no summary the screen says
/// WHY: "nothing was audible" and "the summary is still being written" are
/// different facts and both are worth knowing.
class PastInteractionsScreen extends StatefulWidget {
  final String relationshipId;

  const PastInteractionsScreen({super.key, required this.relationshipId});

  @override
  State<PastInteractionsScreen> createState() => _PastInteractionsScreenState();
}

/// The same sentences the web and the Today card use, for the same reason: the
/// reader should not have to learn two vocabularies for one thing.
const _noSummaryReason = {
  'collecting': 'Still listening — they are together now.',
  'pending': 'Heard. The summary is being written.',
  'skipped_silent': 'Seen, but nothing was audible.',
  'skipped_thin': 'Too little was said to summarise.',
  'skipped_unconfigured': 'No summariser is configured on this deployment.',
  'failed': 'This one could not be summarised.',
};

class _PastInteractionsScreenState extends State<PastInteractionsScreen> {
  bool _isLoading = true;
  bool _loadError = false;
  Map<String, dynamic>? _relationship;
  List<dynamic> _interactions = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() { _isLoading = true; _loadError = false; });
    try {
      final res = await ApiService.getInteractions(widget.relationshipId);
      if (res['statusCode'] == 200) {
        final data = res['data'];
        setState(() {
          _relationship = data['relationship'];
          _interactions = data['interactions'] ?? [];
        });
      } else {
        // Reached the server but it would not serve this person (404/401/500).
        setState(() => _loadError = true);
      }
    } catch (e) {
      // Never reached the server at all -- a timeout or a socket error. This is
      // the blank-screen case: say so, and offer to try again, rather than
      // sitting on a spinner or a bare "not found".
      debugPrint('Error loading past interactions: $e');
      if (mounted) setState(() => _loadError = true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  static String _clock(String timestamp) =>
      DateFormat('h:mm a').format(DateTime.parse(timestamp).toLocal());

  /// "Today", "Yesterday", "Tuesday 18 November" -- the heading a day of
  /// meetings sits under.
  static String _dayLabel(String timestamp) {
    final d = DateTime.parse(timestamp).toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final that = DateTime(d.year, d.month, d.day);
    final diff = today.difference(that).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    if (d.year == now.year) return DateFormat('EEEE d MMMM').format(d);
    return DateFormat('d MMMM y').format(d);
  }

  /// Groups the list, which arrives newest first, into runs of one day.
  List<List<dynamic>> get _days {
    final out = <List<dynamic>>[];
    String? key;
    for (final e in _interactions) {
      final k = DateTime.parse(e['timestamp']).toLocal().toString().substring(0, 10);
      if (k != key) {
        out.add(<dynamic>[]);
        key = k;
      }
      out.last.add(e);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: Colors.transparent,   // LocusGround paints the page
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (_relationship == null) {
      return Scaffold(
        backgroundColor: Colors.transparent,   // LocusGround paints the page
        appBar: AppBar(
          title: Text(_loadError ? 'Could not load' : 'Person not found'),
          backgroundColor: Colors.transparent,
          elevation: 0,
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_loadError ? Icons.wifi_off_rounded : Icons.person_off_outlined,
                    size: 40, color: AppColors.textMuted),
                const SizedBox(height: 14),
                Text(
                  _loadError
                      ? "Couldn't reach the server. Check that the phone is on the "
                        'same Wi-Fi as the LOCUS backend, then try again.'
                      : 'That person could not be loaded.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.5),
                ),
                if (_loadError) ...[
                  const SizedBox(height: 18),
                  FilledButton.icon(
                    onPressed: _loadData,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Try again'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final name = (_relationship!['person_name'] ?? 'Someone').toString();
    final initial = name.isNotEmpty ? name[0].toUpperCase() : '?';
    final type = (_relationship!['relationship_type'] ?? '').toString();
    final subjectId = _relationship!['user_id']?.toString();
    final spoken = _interactions
        .where((e) => (e['conversation']?['summary'] ?? '').toString().isNotEmpty)
        .length;

    return Scaffold(
      backgroundColor: Colors.transparent,   // LocusGround paints the page
      appBar: AppBar(
        title: const Text('Interaction history'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
          children: [
            _header(name, initial, type),
            const SizedBox(height: 20),
            if (_interactions.isNotEmpty) ...[
              _stats(spoken),
              const SizedBox(height: 16),
            ],
            if (_interactions.isEmpty)
              _empty(name)
            else
              for (final day in _days) _dayCard(day, subjectId),
          ],
        ),
      ),
    );
  }

  Widget _header(String name, String initial, String type) => Row(
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: AppColors.primary,
            child: Text(initial,
                style: const TextStyle(
                    fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.onPrimary)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style: TextStyle(
                        fontSize: 21, fontWeight: FontWeight.bold, color: AppColors.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  type.isEmpty
                      ? 'Every time the camera has recognised them'
                      : '$type · every time the camera has recognised them',
                  style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        ],
      );

  /// The three facts that answer the question the screen is opened with --
  /// when did they last meet, and how often -- without any scrolling.
  Widget _stats(int spoken) {
    Widget cell(String label, String value) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label.toUpperCase(),
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: .5,
                        color: AppColors.textMuted)),
                const SizedBox(height: 3),
                Text(value,
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
              ],
            ),
          ),
        );

    final last = _interactions.first['timestamp'];
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      // IntrinsicHeight gives the stretch-Row a bounded height so the hairline
      // VerticalDividers size to the cells instead of being handed h=Infinity by
      // the ListView -- the same "forces an infinite height" crash the rows had.
      // Safe here: the cells are plain text columns (no Wrap), so the whole
      // subtree has well-defined intrinsics.
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            cell('Times seen', '${_interactions.length}'),
            VerticalDivider(width: 1, thickness: 1, color: AppColors.border),
            cell('Last seen', '${_dayLabel(last)}, ${_clock(last)}'),
            VerticalDivider(width: 1, thickness: 1, color: AppColors.border),
            cell('Kept', '$spoken'),
          ],
        ),
      ),
    );
  }

  /// A day is the card; each meeting is a row on a hairline rail inside it.
  /// Previously every meeting was its own bordered card with its own shadow,
  /// which is a level of nesting the content never justified.
  Widget _dayCard(List<dynamic> day, String? subjectId) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
          boxShadow: [BoxShadow(color: AppColors.shadow, blurRadius: 4, offset: Offset(0, 2))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.forum_outlined, size: 15, color: AppColors.primary),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(_dayLabel(day.first['timestamp']),
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                ),
                Text(day.length == 1 ? 'once' : '${day.length} times',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              ],
            ),
            const SizedBox(height: 10),
            for (int i = 0; i < day.length; i++)
              _InteractionRow(
                key: ValueKey(day[i]['_id']),
                event: day[i],
                subjectId: subjectId,
                isLast: i == day.length - 1,
              ),
          ],
        ),
      );

  Widget _empty(String name) {
    final first = name.trim().split(' ').first;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 44, horizontal: 24),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Icon(Icons.person_off_outlined, size: 32, color: AppColors.textMuted.withOpacity(0.6)),
          const SizedBox(height: 12),
          Text('No meetings recorded yet.',
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 6),
          Text(
            'The next time the camera recognises $first, it will appear here — '
            'with a summary of what was said, if anything was audible.',
            style: TextStyle(fontSize: 13, color: AppColors.textMuted, height: 1.5),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

/// One meeting.
///
/// Stateful only because of the transcript: it is fetched on request and never
/// shown beside the summary, since these are the verbatim words of a private
/// conversation and they expire on the keyframe clock. has_transcript decides
/// whether the control exists at all.
class _InteractionRow extends StatefulWidget {
  final Map<dynamic, dynamic> event;
  final String? subjectId;
  final bool isLast;

  const _InteractionRow({
    super.key,
    required this.event,
    required this.subjectId,
    required this.isLast,
  });

  @override
  State<_InteractionRow> createState() => _InteractionRowState();
}

class _InteractionRowState extends State<_InteractionRow> {
  String? _text;
  // idle | loading | open | gone
  String _state = 'idle';

  Future<void> _showWords() async {
    if (_text != null) {
      setState(() => _state = 'open');
      return;
    }
    setState(() => _state = 'loading');
    final words = await ApiService.getConversationTranscript(
      widget.event['_id'].toString(),
      userId: widget.subjectId,
    );
    if (!mounted) return;
    // null is the ordinary 410, not a fault: the words aged out between the
    // list being drawn and the button being pressed.
    setState(() {
      _text = words;
      _state = words == null ? 'gone' : 'open';
    });
  }

  /// "40s of talking", "4 min of talking" -- heard_seconds is a measurement,
  /// so it is reported as one.
  String? _heardFor(num? seconds) {
    if (seconds == null || seconds <= 0) return null;
    if (seconds < 90) return '${seconds.round()}s of talking';
    return '${(seconds / 60).round()} min of talking';
  }

  Widget _chip(String text, {IconData? icon, bool teal = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: teal ? AppColors.primaryLight : AppColors.surface2,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 11, color: teal ? AppColors.primaryText : AppColors.textMuted),
              const SizedBox(width: 3),
            ],
            Text(text,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: teal ? FontWeight.w600 : FontWeight.normal,
                    color: teal ? AppColors.primaryText : AppColors.textMuted)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final c = e['conversation'] as Map?;
    final summary = (c?['summary'] ?? '').toString();
    final topics = (c?['topics'] ?? '').toString();
    final heard = _heardFor(c?['heard_seconds'] as num?);
    final hasWords = c?['has_transcript'] == true;
    final time = DateFormat('h:mm a').format(DateTime.parse(e['timestamp']).toLocal());

    // The rail is the content's left border, so the line is always exactly as
    // tall as the row. The old timeline wrapped everything in IntrinsicHeight to
    // size a stretch-Row rail to its sibling -- but IntrinsicHeight queries the
    // intrinsic height of its whole subtree, and the Wrap of chips below has no
    // intrinsic height, so it threw "BoxConstraints forces an infinite height".
    // The day card then failed to lay out and the whole list rendered blank,
    // even though the interactions had loaded.
    return Stack(
      children: [
        Container(
          margin: const EdgeInsets.only(left: 4),   // put the 1px line under the dot's centre
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: widget.isLast ? Colors.transparent : AppColors.border,
                width: 1,
              ),
            ),
          ),
          child: Padding(
            padding: EdgeInsets.only(left: 13, bottom: widget.isLast ? 10 : 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                  Wrap(
                    spacing: 7,
                    runSpacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(time,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textSecondary)),
                      if (heard != null) _chip(heard),
                      // The wearer's phone is the only thing that reports a
                      // position, so that is what the badge says.
                      if (e['location'] != null)
                        _chip('Location logged from app', icon: Icons.place_outlined, teal: true),
                    ],
                  ),
                  const SizedBox(height: 4),

                  // The headline: what was actually said. Nothing else on the
                  // row competes with it.
                  if (summary.isNotEmpty)
                    Text(summary,
                        style: TextStyle(
                            fontSize: 15, color: AppColors.textPrimary, height: 1.45))
                  else
                    Text(
                      _noSummaryReason[c?['status']] ?? 'They were seen together.',
                      style: TextStyle(
                          fontSize: 13,
                          fontStyle: FontStyle.italic,
                          color: AppColors.textMuted,
                          height: 1.45),
                    ),

                  if (topics.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(topics,
                        style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
                  ],

                  if (hasWords && _state != 'open') ...[
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: _state == 'loading' ? null : _showWords,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.expand_more,
                                size: 14,
                                color: _state == 'loading'
                                    ? AppColors.textMuted
                                    : AppColors.primaryText),
                            const SizedBox(width: 3),
                            Text(
                              _state == 'loading'
                                  ? 'Fetching…'
                                  : _state == 'gone'
                                      ? 'The words have gone'
                                      : 'Show what was heard',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: _state == 'idle'
                                      ? AppColors.primaryText
                                      : AppColors.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],

                  if (_state == 'open' && _text != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      decoration: BoxDecoration(
                        color: AppColors.surface2,
                        border: Border(
                            left: BorderSide(color: AppColors.primary, width: 3)),
                        borderRadius: BorderRadius.horizontal(right: Radius.circular(8)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_text!,
                              style: TextStyle(
                                  fontSize: 13, color: AppColors.textSecondary, height: 1.5)),
                          const SizedBox(height: 7),
                          Text(
                            'Machine transcription, kept for 36 hours. The summary stays.',
                            style: TextStyle(fontSize: 11, color: AppColors.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Evidence, not decoration: small, so it supports the
                  // sentence above instead of being the thing the eye lands
                  // on. The old 180px black box was the loudest element on a
                  // screen about conversations.
                  if (e['keyframe_id'] != null) ...[
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        '${ApiService.baseUrl}/detection/keyframes/${e['keyframe_id']}/image',
                        height: 120,
                        width: 190,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          // The dot, straddling the line at the top of the row.
          Positioned(
            left: 0,
            top: 5,
            child: Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: AppColors.surface,
                border: Border.all(color: AppColors.primary, width: 2),
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      );
  }
}
