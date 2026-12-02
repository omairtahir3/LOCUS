import {
  Home, Users, Activity, MapPin, Bell, Pill, Package,
  Search, CalendarClock, Images, Settings,
} from 'lucide-react';

/**
 * One source of truth for where a role can go.
 *
 * The sidebar kept FOUR arrays -- caregiverNavItems, caregiverMonitorItems,
 * userNavItems, userMonitorItems -- split across a "Main" and a "Monitoring"
 * heading that described how the team thinks about the system rather than
 * anything the reader wants. A person looking for the location map does not
 * first decide whether locating someone is monitoring.
 *
 * Routes are untouched: every `to` below already exists in App.jsx, and the
 * role guards on those routes are unchanged. This file decides what is
 * ADVERTISED, never what is permitted.
 *
 * Settings is deliberately absent. It lives in the profile menu, where an
 * account-level destination belongs, which keeps the dock inside its width
 * budget: seven items for a caregiver, eight for a wearer. Alerts is absent
 * from the caregiver dock for a different reason -- the bell in the top bar's
 * right-hand group is the same destination, on screen at every width.
 */

// `primary` marks the four that survive into the bottom tab bar under 900px.
// Chosen by what someone opens the app to find, not by menu order.
export const WEARER_ITEMS = [
  { to: '/my-dashboard',   label: 'Today',      icon: Home,          primary: true, end: true },
  { to: '/routine',        label: 'Routine',    icon: CalendarClock },
  // The wearer had no way to reach their own feed from the dock, while the
  // Today card linked straight to it: "Full feed" was the only door, so the
  // whole day's events were reachable only by first landing on Today. The
  // path is /activity, the SHARED route, not the /my-activity one -- that
  // route exists in App.jsx and nothing anywhere links to it, and pointing
  // the dock at it would have split the active state so that arriving from
  // Today's "Full feed" lit no tab at all.
  { to: '/activity',       label: 'Activity',   icon: Activity,      primary: true },
  // Belongings and People are NOT dock items. Both are management screens --
  // enrol a thing, name a face -- reached when the wearer has decided to go
  // and do that, and both already have a door on Today (the Belongings and
  // People cards each carry an "Open") and a second in Settings. A dock entry
  // was a third, competing for width with the places somebody actually opens
  // the app to be. They move to EXTRA_DESTINATIONS below, so the command
  // palette and the More sheet still find them by name.
  { to: '/memory-search',  label: 'Memory',     icon: Search,        primary: true },
  { to: '/my-medications', label: 'Medication', icon: Pill,          primary: true },
  { to: '/keyframes',      label: 'Recent keyframes', icon: Images,   badge: 'faces' },
];

export const CAREGIVER_ITEMS = [
  { to: '/family',         label: 'Family',     icon: Users,         primary: true },
  { to: '/dashboard',      label: 'Today',      icon: Home,          primary: true, end: true },
  { to: '/routine',        label: 'Routine',    icon: CalendarClock },
  { to: '/activity',       label: 'Activity',   icon: Activity },
  { to: '/location',       label: 'Location',   icon: MapPin,        primary: true },
  // Alerts is NOT a dock item. /notifications is still routed and still
  // reachable; what it does not need is a second entrance. The bell sits in
  // the top bar's right-hand group at every width, carries the unread count,
  // and goes to the same page -- so the dock entry was a duplicate of a
  // control already on screen beside it, and the only one of the eight that
  // was.
  //
  // Location and Medication take the primary flags it held, because `primary`
  // decides the bottom tab bar under 900px and dropping Alerts would have
  // left a caregiver two tabs. They are the two standing questions -- where
  // are they, and did they take it -- where an alert is something that
  // arrives rather than something you go looking for.
  { to: '/medications',    label: 'Medication', icon: Pill,          primary: true },
  { to: '/keyframes',      label: 'Recent keyframes', icon: Images,   badge: 'faces' },
];

export const isCaregiver = (user) =>
  user?.role === 'caregiver' || user?.role === 'admin';

export const itemsFor = (user) =>
  isCaregiver(user) ? CAREGIVER_ITEMS : WEARER_ITEMS;

/**
 * Reachable, but not dock destinations.
 *
 * /keyframes is NOT listed here: it is a dock item in both roles above, and
 * an entry in both lists would print it twice in the command palette and
 * twice in the More sheet. It stays reachable from the People card on Today
 * as well, which is where somebody lands who came looking for a face rather
 * than for the day's frames.
 */
export const EXTRA_DESTINATIONS = [
  { to: '/settings',  label: 'Settings', icon: Settings, hint: 'Profile, privacy and storage' },
  // Alerts belongs here now rather than in the caregiver dock. TopDock reads
  // only itemsFor(), so this does not put it back in the top bar; what it
  // keeps is the command palette and the More sheet, which are where somebody
  // goes who is looking for the page by name rather than reacting to the bell.
  // Listed for both roles because /notifications is a shared route and the
  // bell is in the top bar for both.
  { to: '/notifications', label: 'Alerts', icon: Bell, hint: 'Everything the bell has delivered' },
  // Reachable from Today and from Settings in both roles; here so they are
  // also findable by name rather than only by knowing which card to click.
  { to: '/belongings',    label: 'Belongings', icon: Package, hint: 'Enrol an item, or see where one was left' },
  { to: '/relationships', label: 'People',     icon: Users,   hint: 'Name a face, or review who is known' },
];
