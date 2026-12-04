import { useState } from 'react';
import { useAuth } from '../context/AuthContext';
import { User, Bell, Shield, Save, Link as LinkIcon, Users, Package, Sun, Moon, Monitor } from 'lucide-react';
import PrivacyPanel from '../components/Privacy/PrivacyPanel';
import StorageUsage from '../components/Storage/StorageUsage';
import CameraSetup from '../components/Camera/CameraSetup';
import { Link } from 'react-router-dom';
import { authAPI } from '../services/api';
import PageHeader from '../components/Layout/PageHeader';
import { useTheme } from '../hooks/useTheme';

export default function SettingsPage() {
  const { user } = useAuth();
  const { theme, setTheme } = useTheme();
  const [linkEmail, setLinkEmail] = useState('');
  const [linkMsg, setLinkMsg] = useState(null);
  const [saving, setSaving] = useState(false);
  const [prefs, setPrefs] = useState(user?.notification_prefs || { push: true, email: true, missed_dose: true, emergency: true });

  const handleTogglePref = async (key) => {
    const newVal = !prefs[key];
    const newPrefs = { ...prefs, [key]: newVal };
    setPrefs(newPrefs);
    try {
      await authAPI.updatePreferences(newPrefs);
    } catch (err) {
      console.error('Failed to update pref', err);
      setPrefs(prefs); // rollback
    }
  };

  const handleLinkUser = async () => {
    if (!linkEmail) return;
    setSaving(true);
    try {
      // Note: This endpoint lets a USER link a caregiver, not the other way around
      // For the caregiver dashboard, users must link from their app
      setLinkMsg({ type: 'info', text: 'Users must link you as their caregiver from the LOCUS mobile app. Share your email with them.' });
    } catch {
      setLinkMsg({ type: 'error', text: 'Failed to link user' });
    } finally {
      setSaving(false);
    }
  };

  return (
    <div style={{ maxWidth: 700 }}>
      <PageHeader title="Settings" />

      {/* Profile */}
      <div className="card mb-4">
        <div className="card-header" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <User size={18} />
            <div className="card-title">Profile Information</div>
          </div>
          {(user?.picture || user?.profile_picture) ? (
            <img loading="lazy" decoding="async" 
              src={user.picture || user.profile_picture} 
              alt="" 
              referrerPolicy="no-referrer"
              crossOrigin="anonymous"
              style={{ width: 44, height: 44, borderRadius: '50%', objectFit: 'cover', border: '2px solid var(--primary)' }} 
              onError={(e) => { e.target.style.display = 'none'; }}
            />
          ) : (
            <div style={{ width: 44, height: 44, borderRadius: '50%', background: 'var(--primary)', color: '#fff', display: 'flex', alignItems: 'center', justifyContent: 'center', fontWeight: 'bold', fontSize: '1.2rem' }}>
              {user?.name?.charAt(0)?.toUpperCase() || 'U'}
            </div>
          )}
        </div>
        <div className="grid-2">
          <div className="form-group">
            <label className="form-label">Full Name</label>
            <input className="form-input" value={user?.name || ''} readOnly style={{ background: 'var(--bg)' }} />
          </div>
          <div className="form-group">
            <label className="form-label">Email</label>
            <input className="form-input" value={user?.email || ''} readOnly style={{ background: 'var(--bg)' }} />
          </div>
          <div className="form-group">
            <label className="form-label">Role</label>
            <input className="form-input" value={user?.role || 'caregiver'} readOnly style={{ background: 'var(--bg)', textTransform: 'capitalize' }} />
          </div>
          <div className="form-group">
            <label className="form-label">Phone</label>
            <input className="form-input" value={user?.phone || 'Not set'} readOnly style={{ background: 'var(--bg)' }} />
          </div>
        </div>
      </div>

      {/* Pairing comes first: privacy is about what that camera may keep. */}
      <CameraSetup />

      {/* Privacy Mode, and the rooms and places that switch recording off by
          themselves. Above Personal Belongings deliberately: what the camera
          must NOT see belongs before what it is told to look for. */}
      {/* Appearance. Three choices rather than a switch: "system" is the
          default because this app gets opened at every hour and the device
          already knows which one is wanted at 3am. The other two are for
          when it is wrong. */}
      <div className="card mb-4">
        <div className="card-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <Sun size={18} style={{ color: 'var(--primary-text)' }} />
            <div style={{ flex: 1 }}>
              <div className="card-title">Appearance</div>
              <div style={{ fontSize: '0.85rem', color: 'var(--text-secondary)' }}>
                Light, dark, or whatever this device is set to
              </div>
            </div>
          </div>
        </div>
        <div className="seg" role="group" aria-label="Theme">
          {[
            { id: 'system', label: 'System', Icon: Monitor },
            { id: 'light', label: 'Light', Icon: Sun },
            { id: 'dark', label: 'Dark', Icon: Moon },
          ].map(({ id, label, Icon }) => (
            <button
              key={id}
              type="button"
              className={`seg-btn${theme === id ? ' is-on' : ''}`}
              aria-pressed={theme === id}
              onClick={() => setTheme(id)}
            >
              <Icon size={14} aria-hidden="true" /> {label}
            </button>
          ))}
        </div>
      </div>

      <div className="card mb-4">
        <div className="card-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <Shield size={18} style={{ color: 'var(--primary-text)' }} />
            <div style={{ flex: 1 }}>
              <div className="card-title">Privacy</div>
              <div style={{ fontSize: '0.85rem', color: 'var(--text-secondary)' }}>
                What the camera records, and where it stops by itself
              </div>
            </div>
          </div>
        </div>
        <div style={{ padding: '0 4px' }}>
          <PrivacyPanel />
        </div>
      </div>

      {/* Storage, device and cloud (Module 6 FE-4, Module 10 FE-5). Beside
          Privacy because both answer the same question -- what is being kept
          about me, and for how long. */}
      <div className="card mb-4">
        <div style={{ padding: '0 4px' }}>
          <StorageUsage />
        </div>
      </div>

      {/* Personal belongings. The phone keeps this in Settings so the web does
          too, and a desk is where adding ten to fifteen photographs is bearable. */}
      <div className="card mb-4">
        <div className="card-header" style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
          <Package size={20} style={{ color: 'var(--primary-text)' }} />
          <div style={{ flex: 1 }}>
            <div className="card-title">Personal Belongings</div>
            <div style={{ fontSize: '0.85rem', color: 'var(--text-secondary)' }}>
              The items the camera watches for, and their enrolment photographs
            </div>
          </div>
          <Link to="/belongings" className="btn btn-primary">Manage</Link>
        </div>
      </div>


      <div className="card mb-4">
        <div className="card-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <LinkIcon size={18} />
            <div className="card-title">Link a Family Member</div>
          </div>
        </div>
        <p className="text-sm text-muted mb-4">
          To monitor a family member, they need to add your email as a caregiver from their LOCUS mobile app.
          Your registered email: <strong>{user?.email}</strong>
        </p>
        {linkMsg && (
          <div className={`auth-error`} style={{
            background: linkMsg.type === 'info' ? 'var(--info-light)' : 'var(--danger-light)',
            color: linkMsg.type === 'info' ? '#1E40AF' : '#991B1B',
          }}>
            {linkMsg.text}
          </div>
        )}
      </div>

      {/* Relationships */}
      {(user?.role === 'caregiver' || user?.role === 'user' || user?.role === 'normal_user') && (
        <div className="card mb-4">
          <div className="card-header">
            <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
              <Users size={18} />
              <div className="card-title">Manage Relationships</div>
            </div>
          </div>
          <p className="text-sm text-muted mb-4">
            View recognized faces, resolve duplicates, and merge incorrectly separated records for your family members.
          </p>
          <Link to="/relationships" className="btn btn-primary" style={{ display: 'inline-flex', alignItems: 'center', gap: 8, textDecoration: 'none' }}>
            <Users size={16} />
            Manage Face Data
          </Link>
        </div>
      )}

      {/* Notification Preferences */}
      <div className="card mb-4">
        <div className="card-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <Bell size={18} />
            <div className="card-title">Notification Preferences</div>
          </div>
        </div>
        <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
          {[
            { label: 'Push Notifications', desc: 'Get push notifications for all alerts', key: 'push' },
            { label: 'Email Notifications', desc: 'Receive email alerts for critical events', key: 'email' },
            { label: 'Missed Dose Alerts', desc: 'Get notified when a family member misses a dose', key: 'missed_dose' },
            { label: 'Emergency Alerts', desc: '"I\'m Lost" and panic button notifications', key: 'emergency' },
          ].map(pref => (
            <div key={pref.key} style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <div>
                <div className="text-sm font-bold">{pref.label}</div>
                <div className="text-xs text-muted">{pref.desc}</div>
              </div>
              <label style={{ position: 'relative', width: 44, height: 24, cursor: 'pointer' }}>
                <input 
                  type="checkbox" 
                  checked={!!prefs[pref.key]} 
                  onChange={() => handleTogglePref(pref.key)}
                  style={{ opacity: 0, width: 0, height: 0 }} 
                />
                <span style={{
                  position: 'absolute', inset: 0, borderRadius: 12,
                  background: prefs[pref.key] ? 'var(--primary)' : 'var(--border)',
                  transition: 'background 0.2s',
                }}>
                  <span style={{
                    position: 'absolute', top: 2, left: prefs[pref.key] ? 22 : 2,
                    width: 20, height: 20, borderRadius: '50%', background: 'white',
                    transition: 'left 0.2s', boxShadow: 'var(--shadow-sm)',
                  }} />
                </span>
              </label>
            </div>
          ))}
        </div>
      </div>

      {/* Security */}
      <div className="card">
        <div className="card-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <Shield size={18} />
            <div className="card-title">Security</div>
          </div>
        </div>
        <button className="btn btn-secondary btn-sm">Change Password</button>
      </div>
    </div>
  );
}
