import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import '../../services/api_service.dart';
import '../../services/socket_service.dart';
import '../chat/chat_screen.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  List<dynamic> _notifications = [];
  int _unreadCount = 0;
  bool _loading = true;
  String _filter = 'all';

  List<Map<String, String>> get _filters {
    return [
      {'key': 'all', 'label': 'All'},
      {'key': 'unread', 'label': 'Unread'},
      if (ApiService.userRole != 'caregiver') {'key': 'dose_reminder', 'label': 'Reminders'},
      {'key': 'missed', 'label': 'Missed'},
      {'key': 'camera_off_alert', 'label': 'Camera Off'},
      {'key': 'alerts', 'label': 'Alerts'},
    ];
  }

  static Map<String, Map<String, dynamic>> _typeConfig = {
    'missed_dose': {'icon': Icons.medication, 'color': AppColors.danger, 'bg': AppColors.dangerLight, 'label': 'Missed Dose'},
    'dose_confirmed': {'icon': Icons.check_circle, 'color': AppColors.success, 'bg': AppColors.successLight, 'label': 'Confirmed'},
    'dose_reminder': {'icon': Icons.notifications, 'color': AppColors.info, 'bg': AppColors.infoLight, 'label': 'Reminder'},
    'camera_off_alert': {'icon': Icons.warning_amber, 'color': AppColors.warning, 'bg': AppColors.warningLight, 'label': 'Camera Off'},
    'emergency': {'icon': Icons.warning_amber, 'color': AppColors.warning, 'bg': AppColors.warningLight, 'label': 'Emergency'},
    'escalated': {'icon': Icons.warning, 'color': AppColors.danger, 'bg': AppColors.dangerLight, 'label': 'Escalated Alert'},
    'status_check': {'icon': Icons.notifications, 'color': AppColors.accent, 'bg': AppColors.accentLight, 'label': 'Status Check'},
    'caregiver_message': {'icon': Icons.message, 'color': AppColors.primary, 'bg': AppColors.primaryLight, 'label': 'Message'},
    'consecutive_misses': {'icon': Icons.error_outline, 'color': AppColors.danger, 'bg': AppColors.dangerLight, 'label': 'Consecutive Misses'},
    'declining_adherence': {'icon': Icons.trending_down, 'color': AppColors.warning, 'bg': AppColors.warningLight, 'label': 'Adherence Alert'},
    'low_confidence_detections': {'icon': Icons.help_outline, 'color': AppColors.warning, 'bg': AppColors.warningLight, 'label': 'Detection Alert'},
  };

  @override
  void initState() {
    super.initState();
    _loadNotifs();
    // Live, rather than only when this screen is opened or dragged down.
    //
    // This list was read once in initState and then never again, and the
    // server emitted nothing, so a message a caregiver sent from the family
    // page arrived in the database and stopped there. From the sender's side
    // it looked like the send had failed. The server now emits
    // notification:new into the recipient's room as it writes the row.
    SocketService().on('notification:new', _onIncoming);
  }

  @override
  void dispose() {
    SocketService().off('notification:new', _onIncoming);
    super.dispose();
  }

  /// Registered through SocketService rather than on the socket object, so it
  /// survives the socket being rebuilt when the address or the account
  /// changes. See the handler registry in socket_service.dart.
  void _onIncoming(dynamic _) {
    if (mounted) _loadNotifs();
  }

  Future<void> _loadNotifs() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final data = await ApiService.getNotificationsData(
        limit: 50,
        unreadOnly: _filter == 'unread',
      );
      if (!mounted) return;
      setState(() {
        _notifications = data['notifications'] ?? [];
        _unreadCount = data['unread_count'] ?? 0;
      });
    } catch (_) {} finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _clearAllNotifs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Clear All Notifications', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
        content: const Text('Are you sure you want to clear all alerts and notifications?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: AppColors.textSecondary, fontWeight: FontWeight.w600)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear All', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      setState(() {
        _notifications = [];
        _unreadCount = 0;
      });
      try {
        await ApiService.clearAllNotifications();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('All notifications cleared'),
              backgroundColor: AppColors.success,
              duration: Duration(seconds: 2),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to clear notifications: $e'),
              backgroundColor: AppColors.danger,
            ),
          );
          _loadNotifs();
        }
      }
    }
  }

  List<dynamic> get _filtered {
    if (_filter == 'all' || _filter == 'unread') return _notifications;
    return _notifications.where((n) {
      final t = n['type'] as String? ?? '';
      if (_filter == 'missed') return t == 'missed_dose' || t == 'consecutive_misses';
      if (_filter == 'alerts') return t != 'missed_dose' && t != 'consecutive_misses' && t != 'camera_off_alert' && t != 'dose_reminder';
      return t == _filter;
    }).toList();
  }

  /// Who this notification lets you talk to, or null if it is not a message.
  ///
  /// subject_user_id on a chat notification is the SENDER (see
  /// utils/socket.js) -- the other end of the conversation, seen from the
  /// recipient's side. 'emergency' is included because an urgent message
  /// during an SOS is written under that type: the enum has no separate one,
  /// and those are the messages most worth being one tap from.
  String? _chatTargetOf(Map<String, dynamic> n) {
    final type = n['type']?.toString();
    if (type != 'caregiver_message' && type != 'emergency') return null;
    final id = n['subject_user_id']?.toString();
    if (id == null || id.isEmpty || id == 'null') return null;
    // An emergency raised by the monitor itself carries no sender name; only
    // something a person actually wrote can be replied to.
    if ((n['sender']?.toString() ?? '').isEmpty) return null;
    if (n['sender']?.toString() == 'System') return null;
    return id;
  }

  Future<void> _openChat(Map<String, dynamic> n, String userId) async {
    // Opening it is reading it.
    if (n['is_read'] != true && n['_id'] != null) {
      ApiService.markNotificationRead(n['_id'].toString()).catchError((_) {});
      if (mounted) setState(() => n['is_read'] = true);
    }
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          recipientId: userId,
          recipientName: n['sender']?.toString() ?? 'Message',
          isEmergency: n['type'] == 'emergency',
        ),
      ),
    );
  }

  Map<String, dynamic> _getConfig(String? type) {
    return _typeConfig[type] ?? {
      'icon': Icons.notifications_outlined,
      'color': AppColors.textMuted,
      'bg': AppColors.borderLight,
      'label': 'System',
    };
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _loadNotifs,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Notifications', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.pageText)),
                      const SizedBox(height: 2),
                      Text('$_unreadCount unread', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                    ],
                  ),
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () async {
                        await ApiService.markAllNotificationsRead();
                        _loadNotifs();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withAlpha(20),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            Icon(Icons.done_all, size: 14, color: AppColors.primary),
                            SizedBox(width: 4),
                            Text('Mark Read', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary)),
                          ],
                        ),
                      ),
                    ),
                    if (_notifications.isNotEmpty)
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: _clearAllNotifs,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.danger.withAlpha(20),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              Icon(Icons.delete_sweep_outlined, size: 14, color: AppColors.danger),
                              SizedBox(width: 4),
                              Text('Clear All', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.danger)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Filter chips
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _filters.map((f) {
                  final isSelected = _filter == f['key'];
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      showCheckmark: false,
                      selected: isSelected,
                      label: Text(f['label']!),
                      onSelected: (_) {
                        setState(() => _filter = f['key']!);
                        _loadNotifs();
                      },
                      selectedColor: AppColors.primaryLight,
                      labelStyle: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isSelected ? AppColors.primary : AppColors.textSecondary,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 16),

            // Notification list
            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
            else if (_filtered.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(40),
                decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
                child: Column(children: [
                  Icon(Icons.notifications_off_outlined, size: 48, color: AppColors.textMuted),
                  const SizedBox(height: 12),
                  Text('No notifications', style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.textSecondary)),
                  const SizedBox(height: 4),
                  Text("You're all caught up!", style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
                ]),
              )
            else
              Container(
                decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: _filtered.asMap().entries.map((entry) {
                    final n = entry.value;
                    final cfg = _getConfig(n['type']);
                    final isUnread = n['is_read'] != true;
                    // A message notification opens the conversation it came
                    // from. Reading it on a list and then having to find the
                    // person, open their profile and press Message is three
                    // steps to answer something that is already in front of
                    // you -- and in an emergency it is three steps too many.
                    final chatWith = _chatTargetOf(n);
                    return InkWell(
                      onTap: chatWith == null ? null : () => _openChat(n, chatWith),
                      child: Container(
                      // Unread was a wash of primaryLight, a pale blue over
                      // the teal card. The row's ink is the card's white, so
                      // the lighter the wash the less of the notification
                      // could be read. It is the DARKER teal instead, and the
                      // left bar carries the state so the shade does not have
                      // to carry it alone.
                      decoration: BoxDecoration(
                        color: isUnread ? AppColors.surface2 : null,
                        border: Border(
                          left: BorderSide(
                            color: isUnread ? AppColors.primaryLight : Colors.transparent,
                            width: 3,
                          ),
                          bottom: entry.key < _filtered.length - 1
                              ? BorderSide(color: AppColors.borderLight)
                              : BorderSide.none,
                        ),
                      ),
                      padding: const EdgeInsets.fromLTRB(13, 14, 16, 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Icon
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: (cfg['bg'] as Color),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(cfg['icon'] as IconData, size: 16, color: cfg['color'] as Color),
                          ),
                          const SizedBox(width: 12),
                          // Body
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(children: [
                                  Expanded(child: Text(n['title'] ?? '', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: (cfg['bg'] as Color),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(cfg['label'] as String, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: cfg['color'] as Color)),
                                  ),
                                ]),
                                const SizedBox(height: 4),
                                Text(n['message'] ?? '', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                                const SizedBox(height: 4),
                                Text(_formatTime(n['createdAt']), style: TextStyle(fontSize: 13, color: AppColors.textMuted)),
                                if (n['escalated'] == true) ...[
                                  const SizedBox(height: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(color: AppColors.danger, borderRadius: BorderRadius.circular(6)),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.warning_amber_rounded, size: 12, color: Colors.white),
                                        SizedBox(width: 4),
                                        Text('ESCALATED', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Colors.white)),
                                      ],
                                    ),
                                  ),
                                ],
                                if (n['type'] == 'dose_reminder' && n['is_dismissed'] != true) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: [
                                      if (n['medication_log_id'] != null && ApiService.userRole != 'elderly')
                                        ElevatedButton.icon(
                                          onPressed: () async {
                                            await ApiService.updateLog(n['medication_log_id'], 'taken');
                                            _loadNotifs();
                                          },
                                          icon: const Icon(Icons.check_circle, size: 12),
                                          label: const Text('Take', style: TextStyle(fontSize: 13)),
                                          style: ElevatedButton.styleFrom(backgroundColor: AppColors.success, foregroundColor: Colors.white, minimumSize: const Size(60, 26), padding: const EdgeInsets.symmetric(horizontal: 8)),
                                        ),
                                      OutlinedButton.icon(
                                        onPressed: () async {
                                          await ApiService.snoozeNotification(n['_id'], minutes: 10);
                                          _loadNotifs();
                                        },
                                        icon: const Icon(Icons.snooze, size: 12),
                                        label: const Text('Snooze 10m', style: TextStyle(fontSize: 13)),
                                        style: OutlinedButton.styleFrom(minimumSize: const Size(70, 26), padding: const EdgeInsets.symmetric(horizontal: 8)),
                                      ),
                                    ],
                                  ),
                                ],
                                if (n['type'] == 'status_check' && n['acknowledged_at'] == null) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    children: [
                                      ElevatedButton.icon(
                                        onPressed: () async {
                                          await ApiService.respondNotification(n['_id'], "I'm okay, all good!");
                                          _loadNotifs();
                                        },
                                        icon: const Icon(Icons.thumb_up_alt_outlined, size: 12),
                                        label: const Text("I'm Okay", style: TextStyle(fontSize: 13)),
                                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white, minimumSize: const Size(70, 26), padding: const EdgeInsets.symmetric(horizontal: 8)),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: () async {
                                          await ApiService.respondNotification(n['_id'], "Please call me");
                                          _loadNotifs();
                                        },
                                        icon: const Icon(Icons.phone_outlined, size: 12),
                                        label: const Text("Please Call Me", style: TextStyle(fontSize: 13)),
                                        style: OutlinedButton.styleFrom(minimumSize: const Size(70, 26), padding: const EdgeInsets.symmetric(horizontal: 8)),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          // Actions
                          Column(
                            children: [
                              if (isUnread)
                                IconButton(
                                  icon: const Icon(Icons.done, size: 16),
                                  onPressed: () async {
                                    await ApiService.markNotificationRead(n['_id']);
                                    _loadNotifs();
                                  },
                                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                  padding: EdgeInsets.zero,
                                  tooltip: 'Mark read',
                                ),
                              if (n['requires_acknowledgement'] == true && n['acknowledged_at'] == null)
                                TextButton(
                                  onPressed: () async {
                                    await ApiService.acknowledgeNotification(n['_id']);
                                    _loadNotifs();
                                  },
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Text('Ack', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                                ),
                              IconButton(
                                icon: Icon(Icons.delete_outline, size: 16, color: AppColors.textMuted),
                                onPressed: () async {
                                  await ApiService.dismissNotification(n['_id']);
                                  _loadNotifs();
                                },
                                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                padding: EdgeInsets.zero,
                                tooltip: 'Dismiss',
                              ),
                            ],
                          ),
                        ],
                      ),
                      ),
                    );
                  }).toList(),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatTime(String? raw) {
    if (raw == null) return '';
    try {
      return DateTime.parse(raw).toLocal().toString().substring(0, 16);
    } catch (_) {
      return raw;
    }
  }
}
