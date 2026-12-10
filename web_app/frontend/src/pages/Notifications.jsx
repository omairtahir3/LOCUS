import { useState, useEffect } from 'react';
import { useOutletContext } from 'react-router-dom';
import { notificationAPI, userAPI } from '../services/api';
import { useAuth } from '../context/AuthContext';
import { Bell, Pill, AlertTriangle, CheckCircle, Check, Trash2, Filter, Clock, MessageSquare, Mail, ThumbsUp, Phone } from 'lucide-react';
import { formatSmartDate } from '../utils/dateUtils';
import PageHeader from '../components/Layout/PageHeader';
import Loading from '../components/Feedback/Loading';

const typeConfig = {
  missed_dose:       { icon: Pill,  bg: 'var(--danger-light)',  color: 'var(--danger-text)',  label: 'Missed Dose' },
  camera_off_alert:  { icon: AlertTriangle, bg: '#FEF3C7',      color: '#D97706',        label: 'Camera Off' },
  skipped_medicine:  { icon: AlertTriangle, bg: '#FEF3C7',      color: '#D97706',        label: 'Camera Off' },
  dose_confirmed:    { icon: CheckCircle, bg: 'var(--success-light)', color: 'var(--success-text)', label: 'Dose Confirmed' },
  dose_reminder:     { icon: Bell,  bg: 'var(--info-light)',    color: 'var(--info)',    label: 'Reminder' },
  emergency:         { icon: AlertTriangle, bg: 'var(--warning-light)', color: 'var(--warning-text)', label: 'Emergency' },
  status_check:      { icon: Bell,  bg: 'var(--accent-light)',  color: 'var(--accent)',  label: 'Status Check' },
  caregiver_message: { icon: Bell,  bg: 'var(--primary-light)', color: 'var(--primary-text)', label: 'Message' },
  system:            { icon: Bell,  bg: 'var(--surface-hover)', color: 'var(--text-secondary)', label: 'System' },
};

export default function Notifications() {
  const { user } = useAuth();
  // AppLayout hands every page the chat overlay. A message notification is
  // the one kind you answer rather than acknowledge, so it opens the thread.
  const { openChat, openEmergencyChat } = useOutletContext() || {};

  /**
   * Who a notification lets you reply to, or null if it is not a message.
   *
   * subject_user_id on a chat notification is the SENDER -- see
   * utils/socket.js, which sets it to the other end of the conversation as
   * seen from whoever receives it. 'emergency' counts because an urgent
   * message written during an SOS is stored under that type; the enum has no
   * separate one. Anything the system wrote itself has no one to reply to.
   */
  const chatTargetOf = (n) => {
    if (n.type !== 'caregiver_message' && n.type !== 'emergency') return null;
    const id = n.subject_user_id;
    if (!id || !n.sender || n.sender === 'System') return null;
    return { id: String(id), name: n.sender };
  };

  const openThread = (n) => {
    const target = chatTargetOf(n);
    if (!target) return;
    if (!n.is_read) markRead(n._id);
    const open = n.type === 'emergency' ? openEmergencyChat : openChat;
    open?.(target.id, target.name);
  };
  const [notifications, setNotifications] = useState([]);
  const [unreadCount, setUnreadCount] = useState(0);
  const [loading, setLoading] = useState(true);
  const [filter, setFilter] = useState('all');

  useEffect(() => { loadNotifs(); }, [filter]);

  const loadNotifs = async () => {
    try {
      setLoading(true);
      const params = { limit: 50 };
      if (filter === 'unread') params.unread_only = 'true';
      const res = await notificationAPI.getAll(params);
      setNotifications(res.data?.notifications || []);
      setUnreadCount(res.data?.unread_count || 0);
    } catch {} finally { setLoading(false); }
  };

  const markRead = async (id) => {
    await notificationAPI.markRead(id);
    loadNotifs();
  };

  const markAllRead = async () => {
    await notificationAPI.markAllRead();
    loadNotifs();
  };

  const acknowledge = async (id) => {
    await notificationAPI.acknowledge(id);
    loadNotifs();
  };

  const dismiss = async (id) => {
    await notificationAPI.dismiss(id);
    loadNotifs();
  };

  const handleSnoozeNotif = async (id, mins) => {
    await notificationAPI.snooze(id, { snooze_duration_minutes: mins });
    loadNotifs();
  };

  const handleRespondNotif = async (id, responseMsg) => {
    await notificationAPI.respond(id, { message: responseMsg });
    loadNotifs();
  };

  const filtered = notifications.filter(n => {
    if (filter === 'all' || filter === 'unread') return true;
    const t = n.type || '';
    if (filter === 'missed') return t === 'missed_dose' || t === 'consecutive_misses';
    if (filter === 'alerts') return t !== 'missed_dose' && t !== 'consecutive_misses' && t !== 'camera_off_alert' && t !== 'dose_reminder';
    return t === filter;
  });

  return (
    <div>
      <PageHeader
        title="Notifications"
        description={`${unreadCount} unread`}
        actions={
          <button className="btn btn-secondary btn-sm" onClick={markAllRead}>
            <Check size={14} /> Mark All Read
          </button>
        }
      />

      {/* Filter tabs */}
      <div style={{ display: 'flex', gap: 8, marginBottom: 20, flexWrap: 'wrap' }}>
        {[
          { key: 'all', label: 'All' },
          { key: 'unread', label: 'Unread' },
          ...(user?.role !== 'caregiver' ? [{ key: 'dose_reminder', label: 'Reminders' }] : []),
          { key: 'missed', label: 'Missed' },
          { key: 'camera_off_alert', label: 'Camera Off' },
          { key: 'alerts', label: 'Alerts' },
        ].map(f => (
          <button
            key={f.key}
            className={`btn btn-sm ${filter === f.key ? 'btn-primary' : 'btn-secondary'}`}
            onClick={() => setFilter(f.key)}
          >
            {f.label}
          </button>
        ))}
      </div>

      <div className="card" style={{ padding: 0, overflow: 'hidden' }}>
        {loading ? (
          <Loading rows={4} label="Loading notifications" />
        ) : filtered.length === 0 ? (
          <div className="empty-state">
            <Bell size={48} />
            <h3>No notifications</h3>
            <p>You're all caught up!</p>
          </div>
        ) : (
          <div>
            {filtered.map((n) => {
              const cfg = typeConfig[n.type] || typeConfig.system;
              const Icon = cfg.icon;
              return (
                <div
                  key={n._id}
                  className={`notification-item ${!n.is_read ? 'unread' : ''}`}
                  style={{
                    borderBottom: '1px solid var(--border-light)',
                    borderRadius: 0,
                    padding: '16px 20px',
                    cursor: chatTargetOf(n) ? 'pointer' : 'default',
                  }}
                  onClick={chatTargetOf(n) ? () => openThread(n) : undefined}
                  role={chatTargetOf(n) ? 'button' : undefined}
                  tabIndex={chatTargetOf(n) ? 0 : undefined}
                  onKeyDown={chatTargetOf(n) ? (e) => {
                    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openThread(n); }
                  } : undefined}
                >
                  <div className="notification-icon" style={{ background: cfg.bg, color: cfg.color }}>
                    <Icon size={16} />
                  </div>
                  <div className="notification-body" style={{ flex: 1 }}>
                    <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                      <span className="notification-title">{n.title}</span>
                      <span className={`badge ${
                        n.type === 'missed_dose' ? 'badge-danger' :
                        n.type === 'emergency' ? 'badge-warning' :
                        n.type === 'dose_confirmed' ? 'badge-success' : 'badge-neutral'
                      }`} style={{ fontSize: '0.6rem' }}>{cfg.label}</span>
                      {n.escalated && <span className="badge badge-danger" style={{ fontSize: '0.6rem', fontWeight: 800, display: 'inline-flex', alignItems: 'center', gap: 4 }}><AlertTriangle size={11} /> ESCALATED</span>}
                    </div>
                    <div className="notification-message" style={{ marginTop: 4 }}>{n.message}</div>
                    
                    <div style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 6 }}>
                      <span className="notification-time">{formatSmartDate(n.createdAt)}</span>
                      {n.delivery?.email?.sent && <span className="badge badge-neutral" style={{ fontSize: '0.65rem', display: 'inline-flex', alignItems: 'center', gap: 4 }}><Mail size={11} /> Email ✓</span>}
                      {n.delivery?.push?.sent && <span className="badge badge-neutral" style={{ fontSize: '0.65rem', display: 'inline-flex', alignItems: 'center', gap: 4 }}><Bell size={11} /> Push ✓</span>}
                    </div>

                    {['dose_reminder', 'camera_off_alert', 'skipped_medicine'].includes(n.type) && !n.is_dismissed && (
                      <div onClick={(e) => e.stopPropagation()} style={{ display: 'flex', gap: 8, marginTop: 10, flexWrap: 'wrap' }}>
                        {n.medication_log_id && (
                          <button className="btn btn-success btn-sm" style={{ background: '#D1FAE5', color: '#059669', border: '1px solid #059669', fontWeight: 600 }} onClick={async () => {
                            try {
                              await userAPI.updateLog(n.medication_log_id, {
                                status: 'taken',
                                verification_method: user?.role === 'caregiver' ? 'manual_caregiver' : 'manual',
                                notes: user?.role === 'caregiver' ? 'Confirmed by caregiver' : 'Taken (Manual)'
                              });
                              await notificationAPI.acknowledge(n._id);
                              loadNotifs();
                            } catch (err) { console.error(err); }
                          }}>
                            <CheckCircle size={14} style={{ marginRight: 4 }} /> Mark as Taken
                          </button>
                        )}
                        {n.type === 'dose_reminder' && (
                          <>
                            <button className="btn btn-secondary btn-sm" onClick={() => handleSnoozeNotif(n._id, 10)}>
                              <Clock size={14} style={{ marginRight: 4 }} /> Snooze 10m
                            </button>
                            <button className="btn btn-secondary btn-sm" onClick={() => handleSnoozeNotif(n._id, 30)}>
                              <Clock size={14} style={{ marginRight: 4 }} /> +30m
                            </button>
                          </>
                        )}
                      </div>
                    )}

                    {n.type === 'status_check' && !n.acknowledged_at && (
                      <div onClick={(e) => e.stopPropagation()} style={{ display: 'flex', gap: 8, marginTop: 10, flexWrap: 'wrap' }}>
                        <button className="btn btn-primary btn-sm" onClick={() => handleRespondNotif(n._id, "I'm okay, all good!")}>
                          <ThumbsUp size={14} style={{ marginRight: 4 }} /> I'm Okay
                        </button>
                        <button className="btn btn-secondary btn-sm" onClick={() => handleRespondNotif(n._id, "Please call me")}>
                          <Phone size={14} style={{ marginRight: 4 }} /> Please Call Me
                        </button>
                      </div>
                    )}
                  </div>
                  <div onClick={(e) => e.stopPropagation()} style={{ display: 'flex', gap: 4, alignItems: 'center', alignSelf: 'flex-start' }}>
                    {!n.is_read && (
                      <button className="btn btn-ghost btn-sm" onClick={() => markRead(n._id)} title="Mark read">
                        <Check size={14} />
                      </button>
                    )}
                    {n.requires_acknowledgement && !n.acknowledged_at && (
                      <button className="btn btn-primary btn-sm" onClick={() => acknowledge(n._id)}>
                        Acknowledge
                      </button>
                    )}
                    <button className="btn btn-ghost btn-sm" onClick={() => dismiss(n._id)} title="Dismiss">
                      <Trash2 size={14} />
                    </button>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </div>
    </div>
  );
}
