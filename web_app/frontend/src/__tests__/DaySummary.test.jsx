// Smoke test for the caregiver Today screen (DaySummary).
//
// DaySummary fans six requests out at once and then derives the whole page from
// what comes back. The test stubs every one of those endpoints, hands it a day
// with a single timeline event, and checks the screen leaves its loading state
// and shows the day's hero ("Today") with that event on it. It is a mount-and-
// render guard, not a check of every one of the nine cards.
import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { describe, it, expect, vi, beforeEach } from 'vitest';

const h = vi.hoisted(() => ({
  timeline: vi.fn(),
  conversations: vi.fn(),
  lastSeenAll: vi.fn(),
  getSchedule: vi.fn(),
  getAll: vi.fn(),
  apiGet: vi.fn(),
}));

vi.mock('../services/api', () => ({
  default: { get: h.apiGet },
  eventLogsAPI: { timeline: h.timeline, conversations: h.conversations },
  userItemsAPI: { lastSeenAll: h.lastSeenAll },
  medicationAPI: { getSchedule: h.getSchedule },
  notificationAPI: { getAll: h.getAll, markAllRead: vi.fn().mockResolvedValue({}) },
  detectionAPI: { getKeyframeImage: () => 'http://test.local/frame.jpg' },
}));

import DaySummary from '../components/Today/DaySummary';

const renderDay = (props = {}) =>
  render(<MemoryRouter><DaySummary userId="u1" name="Faiza Khan" {...props} /></MemoryRouter>);

beforeEach(() => {
  h.timeline.mockResolvedValue({
    data: {
      items: [{
        at: '2026-12-16T13:05:00.000Z',
        kind: 'social',
        title: 'Faiza was with Omair',
        detail: 'Their son',
      }],
      summary: { rooms: ['kitchen'], activities: 1, social: 1, tracked_minutes: 42 },
      insights: [],
      anomalies: [],
    },
  });
  h.conversations.mockResolvedValue({ data: { conversations: [] } });
  h.lastSeenAll.mockResolvedValue({ data: { items: [], unseen: [] } });
  h.getSchedule.mockResolvedValue({ data: [] });
  h.getAll.mockResolvedValue({ data: { notifications: [] } });
  h.apiGet.mockResolvedValue({ data: null }); // /location/latest -> no fix
});

describe('DaySummary (caregiver Today)', () => {
  it('leaves loading and renders the day hero with a timeline event', async () => {
    renderDay();

    // The hero header of the day timeline.
    expect(await screen.findByText('Today')).toBeInTheDocument();
    // The one event we fed it. findAllByText because the same event shows in
    // both the "Now" panel and the day timeline, which is the intended UI.
    expect((await screen.findAllByText('Faiza was with Omair')).length).toBeGreaterThan(0);
  });

  it('does not crash when the day is completely empty', async () => {
    h.timeline.mockResolvedValue({ data: { items: [], summary: {}, insights: [], anomalies: [] } });

    renderDay();

    // Still reaches the hero, with its empty-day ghost copy.
    expect(await screen.findByText('Today')).toBeInTheDocument();
    expect(
      await screen.findByText(/appear here as the camera recognises them/i),
    ).toBeInTheDocument();
  });
});
