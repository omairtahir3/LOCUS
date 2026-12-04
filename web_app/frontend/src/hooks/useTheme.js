import { useCallback, useEffect, useState } from 'react';

/**
 * Light or dark, chosen in Settings and remembered.
 *
 * Three values, not two. "System" is the default because a care app is used
 * at every hour of the day and the person's own device already knows which
 * one they want at 3am; "light" and "dark" are there for when it is wrong.
 *
 * The attribute goes on <html> rather than <body> so it is set before React
 * mounts (see applyTheme, called from main.jsx) and no frame is ever painted
 * in the wrong theme.
 *
 * ponytail: localStorage and one media query. No provider, no context -- the
 * only thing that reads this is the control in Settings, and the only thing
 * that reacts to it is CSS.
 */
const KEY = 'locus_theme';
const VALUES = ['system', 'light', 'dark'];

export const readTheme = () => {
  try {
    const v = localStorage.getItem(KEY);
    return VALUES.includes(v) ? v : 'system';
  } catch {
    // Private mode, or storage disabled. Not a reason to fail to render.
    return 'system';
  }
};

const prefersDark = () =>
  typeof window !== 'undefined'
  && window.matchMedia?.('(prefers-color-scheme: dark)').matches;

/** Resolve "system" to what the device is actually asking for. */
export const resolveTheme = (choice) =>
  choice === 'system' ? (prefersDark() ? 'dark' : 'light') : choice;

/**
 * Put it on <html>. Exported so main.jsx can call it before the first
 * render -- doing this inside a component means one frame of the wrong
 * colours, which on a dark-to-light switch is a white flash in a dark room.
 */
export function applyTheme(choice = readTheme()) {
  const resolved = resolveTheme(choice);
  document.documentElement.setAttribute('data-theme', resolved);
  return resolved;
}

export function useTheme() {
  const [choice, setChoice] = useState(readTheme);

  const set = useCallback((next) => {
    if (!VALUES.includes(next)) return;
    setChoice(next);
    try { localStorage.setItem(KEY, next); } catch { /* see readTheme */ }
    applyTheme(next);
  }, []);

  // Follow the device while the choice is "system": somebody on an automatic
  // schedule should not have to reload at sunset.
  useEffect(() => {
    applyTheme(choice);
    if (choice !== 'system') return undefined;
    const mq = window.matchMedia?.('(prefers-color-scheme: dark)');
    if (!mq) return undefined;
    const onChange = () => applyTheme('system');
    mq.addEventListener('change', onChange);
    return () => mq.removeEventListener('change', onChange);
  }, [choice]);

  return { theme: choice, resolved: resolveTheme(choice), setTheme: set, options: VALUES };
}
