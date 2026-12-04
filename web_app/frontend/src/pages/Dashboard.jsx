import { useState, useEffect } from 'react';
import { Link, useNavigate, useOutletContext } from 'react-router-dom';
import { caregiverAPI, notificationAPI } from '../services/api';
import { useAuth } from '../context/AuthContext';
import { useSelectedUser } from '../context/SelectedUserContext';
import DaySummary from '../components/Today/DaySummary';
import { formatClockTime } from '../utils/dateUtils';
import { adherencePct, NO_DATA, NO_DATA_LABEL } from '../utils/adherence';
import {
  Users, Pill, AlertTriangle, Bell, CheckCircle,
  Clock, ChevronRight, Activity, TrendingUp, Calendar,
  ArrowUpRight, MoreHorizontal, XCircle, EyeOff
} from 'lucide-react';

const AVATAR_COLORS = ['#0D9488', '#6366F1', '#EC4899', '#F59E0B', '#10B981', '#3B82F6'];

// How many notifications the Live Activity card shows. It sits beside Family
// Status, so its job is to stay a sidebar: the newest few, then a way through
// to the rest. Matches the five the Today card shows for the same reason.
const LIVE_ACTIVITY_SHOWN = 5;

export default function Dashboard() {
  const { user } = useAuth();
  const { selectedUser } = useSelectedUser() || {};
  const navigate = useNavigate();
  const [users, setUsers] = useState([]);
  const [summaries, setSummaries] = useState({});
  const [notifications, setNotifications] = useState([]);
  // The card shows the five most recent unread. This is how many there are in
  // total, so the link to the feed can say so instead of guessing.
  const [unreadCount, setUnreadCount] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);
  const { openChat } = useOutletContext();

  useEffect(() => {
    if (user && user.role !== 'caregiver' && user.role !== 'admin') {
      navigate('/my-dashboard', { replace: true });
      return;
    }
    loadData();
    // Refresh every 30s — not 5s — to avoid hammering the backend
    const interval = setInterval(() => {
      if (!document.hidden) loadData();
    }, 30000);
    return () => clearInterval(interval);
  }, []);

  const loadData = async () => {
    try {
      const [usersRes, notifsRes] = await Promise.all([
        caregiverAPI.getUsers(),
        notificationAPI.getAll({ limit: 5, unread_only: true }),
      ]);
      const userList = usersRes.data || [];
      setUsers(userList);
      setNotifications(notifsRes.data?.notifications || []);
      setUnreadCount(notifsRes.data?.unread_count ?? 0);

      const sums = {};
      await Promise.all(
        userList.map(async (u) => {
          try {
            const res = await caregiverAPI.getUserSummary(u._id);
            sums[u._id] = res.data;
          } catch { sums[u._id] = null; }
        })
      );
      setSummaries(sums);
    } catch (err) {
      console.error('Load data error:', err);
      setError(`Could not load dashboard data.`);
    } finally {
      setLoading(false);
    }
  };

  // The dose aggregates that fed the old hero are gone with it. They summed
  // today_adherence, which is labelled today and carries period '7_days', so
  // every one of them stated a week's figure as a day's.
  if (loading && users.length === 0) {
    return (
      <div className="empty-state" style={{ minHeight: '60vh', display: 'flex', flexDirection: 'column', justifyContent: 'center' }}>
        <div style={{ width: 40, height: 40, border: '3px solid var(--border)', borderTopColor: 'var(--primary)', borderRadius: '50%', animation: 'spin 1s linear infinite', margin: '0 auto 20px' }} />
        <p>Syncing your care network...</p>
        <style>{`@keyframes spin { to { transform: rotate(360deg); } }`}</style>
      </div>
    );
  }

  return (
    <div className="dashboard-wrapper">
      <style>{`
        .dashboard-wrapper {
          animation: fadeIn 0.5s ease-out;
        }
        @keyframes fadeIn {
          from { opacity: 0; transform: translateY(10px); }
          to { opacity: 1; transform: translateY(0); }
        }
        
        /* A 3px rail reading top-to-bottom: identity without tinting the card,
           so the value keeps its ink token and stays legible. */

        /* 4px is enough to feel alive; 4px of lift at 0.3s read as drifting. */

        @media (prefers-reduced-motion: reduce) {
          .dashboard-wrapper { animation: none; }
        }

        /* The .today feature surface that used to be described here styled an
           element this file does not render -- 95 lines of dead CSS. Its
           gradient was the one good thing in it and now dresses the day
           header in index.css (.bento-head.is-hero), where BOTH dashboards
           reach it instead of neither.

           No backticks in this block: it lives inside a template literal, so
           one would close the string early and the CSS would be parsed as a
           tagged template. */

        .dashboard-grid {
          display: grid;
          grid-template-columns: 1.7fr 1.3fr;
          gap: 24px;
        }
        @media (max-width: 1024px) {
          .dashboard-grid { grid-template-columns: 1fr; }
        }

        .family-grid {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(340px, 1fr));
          gap: 20px;
        }
        @media (max-width: 768px) {
          .family-grid { grid-template-columns: 1fr; }
        }
        .member-card {
          background: var(--surface);
          border-radius: 24px;
          padding: 20px;
          border: 1px solid var(--border);
          transition: all 0.2s;
          display: flex;
          flex-direction: column;
          gap: 16px;
        }
        .member-card:hover {
          border-color: var(--primary-text);
          box-shadow: var(--shadow-md);
        }
        .member-header {
          display: flex;
          align-items: center;
          gap: 12px;
        }
        .member-info h4 {
          font-size: 1rem;
          font-weight: 700;
          color: var(--text-primary);
        }
        .member-info p {
          font-size: 0.75rem;
          color: var(--text-secondary);
        }
        
        .adherence-bar-container {
          height: 6px;
          background: var(--border-light);
          border-radius: 3px;
          overflow: hidden;
          margin-top: 8px;
        }
        .adherence-bar-fill {
          height: 100%;
          transition: width 1s ease-out;
        }

        .notif-item-premium {
          display: flex;
          gap: 16px;
          padding: 16px;
          border-radius: 16px;
          transition: all 0.2s;
          border: 1px solid transparent;
        }
        .notif-item-premium:hover {
          background: var(--surface-hover);
          border-color: var(--border-light);
        }
        .notif-icon-box {
          width: 40px;
          height: 40px;
          border-radius: 12px;
          display: flex;
          align-items: center;
          justify-content: center;
          flex-shrink: 0;
        }
      `}</style>

      {/* The whole day for the selected person: rooms, activities, people,
          belongings, routine findings, location and alerts, with medication as
          one small card. The family roster stays below -- that is the part of
          this page that is genuinely about everyone. */}
      <DaySummary
        userId={selectedUser?._id}
        name={selectedUser?.name}
        homeLocation={summaries[selectedUser?._id]?.user?.home_location}
        canAct
        /* The figure this page already computes for the roster below. The
           API field is named today_adherence but carries period '7_days',
           which is why the badge that renders it says "7-day". */
        adherence={adherencePct(summaries[selectedUser?._id]?.today_adherence)}
        onRefresh={loadData}
        onMessage={selectedUser
          ? () => openChat(selectedUser._id, selectedUser.name)
          : null}
      />

      <div className="dashboard-grid">
        <section>
          <div className="card-header" style={{ marginBottom: 20 }}>
            <h3 className="card-title" style={{ fontSize: '1.1rem' }}>Family Status</h3>
            <Link to="/family" className="btn btn-ghost btn-sm">Manage All</Link>
          </div>
          
          <div className="family-grid">
            {users.length === 0 ? (
              <div className="card" style={{ gridColumn: '1 / -1', textAlign: 'center', padding: 40 }}>
                <Users size={48} style={{ margin: '0 auto 16px', opacity: 0.2 }} />
                <h4>No family members connected</h4>
                <p className="text-muted text-sm">Add members to start monitoring.</p>
              </div>
            ) : (
              users.map((u, i) => {
                const summary = summaries[u._id];
                const adherence = adherencePct(summary?.today_adherence);
                return (
                  <div key={u._id} className="member-card">
                    <div className="member-header">
                      {(u.picture || u.profile_picture) ? (
                        <img loading="lazy" decoding="async" 
                          src={u.picture || u.profile_picture} 
                          alt="" 
                          className="avatar" 
                          referrerPolicy="no-referrer"
                          crossOrigin="anonymous"
                          style={{ objectFit: 'cover', borderRadius: '50%', border: '2px solid var(--primary)' }} 
                          onError={(e) => { e.target.style.display = 'none'; }}
                        />
                      ) : (
                        <div className="avatar" style={{ background: AVATAR_COLORS[i % AVATAR_COLORS.length] }}>
                          {u.name?.charAt(0)?.toUpperCase()}
                        </div>
                      )}
                      <div className="member-info" style={{ flex: 1 }}>
                        <h4>{u.name}</h4>
                        <p>{u.email}</p>
                      </div>
                      <div style={{ display: 'flex', gap: 8 }}>
                        <button onClick={() => openChat(u._id, u.name)} className="btn btn-icon btn-ghost btn-sm" title="Open Chat">
                          <svg className="w-[18px] h-[18px]" fill="none" stroke="currentColor" viewBox="0 0 24 24"><path strokeLinecap="round" strokeLinejoin="round" strokeWidth="2" d="M8 12h.01M12 12h.01M16 12h.01M21 12c0 4.418-4.03 8-9 8a9.863 9.863 0 01-4.255-.949L3 20l1.395-3.72C3.512 15.042 3 13.574 3 12c0-4.418 4.03-8 9-8s9 3.582 9 8z" /></svg>
                        </button>
                        <Link to={`/family/${u._id}`} className="btn btn-icon btn-ghost btn-sm">
                          <ArrowUpRight size={18} />
                        </Link>
                      </div>
                    </div>
                    
                    <div>
                      <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '0.8rem', fontWeight: 700 }}>
                        <span style={{ color: 'var(--text-secondary)' }}>Daily Adherence</span>
                        {adherence === null
                          ? <span style={{ color: 'var(--text-muted)' }} title={NO_DATA_LABEL}>{NO_DATA}</span>
                          : <span style={{ color: adherence >= 80 ? 'var(--success-text)' : 'var(--warning-text)' }}>{adherence}%</span>}
                      </div>
                      <div className="adherence-bar-container">
                        <div 
                          className="adherence-bar-fill" 
                          style={{ 
                            width: `${adherence}%`, 
                            background: adherence >= 80 ? 'var(--success)' : adherence >= 50 ? 'var(--warning)' : 'var(--danger)' 
                          }} 
                        />
                      </div>
                    </div>

                    <div style={{ display: 'flex', gap: '8px' }}>
                      <div className="badge badge-neutral" style={{ fontSize: '0.65rem', flex: 1, justifyContent: 'center' }}>
                        {summary?.medications?.length || 0} Meds
                      </div>
                      <div className={`badge ${summary?.today_adherence?.missed > 0 ? 'badge-danger' : 'badge-success'}`} style={{ fontSize: '0.65rem', flex: 1, justifyContent: 'center' }}>
                        {summary?.today_adherence?.missed || 0} Missed
                      </div>
                    </div>
                  </div>
                );
              })
            )}
          </div>
        </section>

        <section>
          <div className="card" style={{ height: '100%', borderRadius: 28 }}>
            <div className="card-header" style={{ marginBottom: 12 }}>
              <h3 className="card-title" style={{ fontSize: '1.1rem' }}>Live Activity</h3>
              <Link to="/notifications" className="btn btn-ghost btn-sm">View Feed</Link>
            </div>
            
            <div className="notif-list">
              {notifications.length === 0 ? (
                <div style={{ textAlign: 'center', padding: '60px 0' }}>
                  <Bell size={40} style={{ margin: '0 auto 12px', opacity: 0.1 }} />
                  <p className="text-muted text-sm">No recent activity.</p>
                </div>
              ) : (
                /* Five, and sliced here rather than trusted from the request.
                   The API is asked for five, but this card is beside Family
                   Status and has to stay about that height whatever the
                   endpoint returns -- a limit that is raised elsewhere, or an
                   endpoint that ignores it, must not silently turn this back
                   into a full-page list. The count on the button below says
                   how many there really are. */
                notifications.slice(0, LIVE_ACTIVITY_SHOWN).map((n) => (
                  <div key={n._id} className="notif-item-premium">
                    <div className="notif-icon-box" style={{
                      background: n.type === 'missed_dose' ? 'var(--danger-light)' : 
                                  n.type === 'emergency' ? 'var(--warning-light)' : 'var(--info-light)',
                      color: n.type === 'missed_dose' ? 'var(--danger)' :
                             n.type === 'emergency' ? 'var(--warning)' : 'var(--info)'
                    }}>
                      {n.type === 'missed_dose' ? <Pill size={18} /> :
                       n.type === 'emergency' ? <AlertTriangle size={18} /> :
                       <Activity size={18} />}
                    </div>
                    <div style={{ flex: 1 }}>
                      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start' }}>
                        <h5 style={{ fontSize: '0.9rem', fontWeight: 700, margin: 0 }}>{n.title}</h5>
                        <span style={{ fontSize: '0.7rem', color: 'var(--text-muted)' }}>
                          {formatClockTime(n.createdAt)}
                        </span>
                      </div>
                      <p style={{ fontSize: '0.8rem', color: 'var(--text-secondary)', marginTop: 2, marginBottom: 0 }}>{n.message}</p>
                    </div>
                  </div>
                ))
              )}
            </div>
            
            {notifications.length > 0 && (
              <div style={{ marginTop: 16 }}>
                {/* The way to the rest of the feed, and the only control here.
                    The number comes from the API's own unread_count, so the
                    link never claims a total the list cannot account for --
                    and when there is nothing beyond the five shown it says no
                    number at all.

                    "Clear all" used to sit under it. It called markAllRead,
                    which marks every notification for every person this
                    caregiver watches as seen -- a destructive, irreversible
                    action, one tap from a summary card, with no confirmation
                    and no undo. A card that shows five of ninety-four is a
                    place to go and read them, not a place to dismiss them
                    unread. The notifications page still offers it, where the
                    person can see what they are clearing. */}
                <Link to="/notifications" className="btn btn-secondary w-full" style={{ borderRadius: 12 }}>
                  {unreadCount > notifications.length
                    ? `See all ${unreadCount} notifications`
                    : 'See all notifications'}
                </Link>
              </div>
            )}
          </div>
        </section>
      </div>
    </div>
  );
}
