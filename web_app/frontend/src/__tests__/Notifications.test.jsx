// Smoke tests for the Notifications screen.
//
// They render the real page with the network (services/api), the auth context
// and the router outlet stubbed, and check the two states a caregiver actually
// sees: an empty inbox, and an inbox with one alert in it. The point is to fail
// loudly if the screen throws on mount or stops showing a notification's title
// and message, not to exercise every filter and button.
import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import { describe, it, expect, vi, beforeEach } from 'vitest';

// Hoisted so the module mock below and the tests share the same fns.
const h = vi.hoisted(() => ({
  getAll: vi.fn(),
  markRead: vi.fn().mockResolvedValue({}),
  markAllRead: vi.fn().mockResolvedValue({}),
  dismiss: vi.fn().mockResolvedValue({}),
  respond: vi.fn().mockResolvedValue({}),
  snooze: vi.fn().mockResolvedValue({}),
  updateLog: vi.fn().mockResolvedValue({}),
}));

vi.mock('../services/api', () => ({
  default: { get: vi.fn().mockResolvedValue({ data: {} }) },
  notificationAPI: {
    getAll: h.getAll, markRead: h.markRead, markAllRead: h.markAllRead,
    dismiss: h.dismiss, respond: h.respond, snooze: h.snooze,
  },
  userAPI: { updateLog: h.updateLog },
}));

vi.mock('../context/AuthContext', () => ({
  useAuth: () => ({ user: { _id: 'cg1', role: 'caregiver', name: 'Omair' } }),
}));

// The page reads the chat openers off the router outlet; it tolerates none, so
// an empty object is enough and keeps MemoryRouter/Link real for everything else.
vi.mock('react-router-dom', async (importOriginal) => ({
  ...(await importOriginal()),
  useOutletContext: () => ({}),
}));

import Notifications from '../pages/Notifications';

const renderPage = () =>
  render(<MemoryRouter><Notifications /></MemoryRouter>);

beforeEach(() => {
  h.getAll.mockReset();
});

describe('Notifications screen', () => {
  it('shows the empty state when there are no notifications', async () => {
    h.getAll.mockResolvedValue({ data: { notifications: [], unread_count: 0 } });

    renderPage();

    expect(await screen.findByText('No notifications')).toBeInTheDocument();
    expect(screen.getByText("You're all caught up!")).toBeInTheDocument();
  });

  it('renders a notification title, message and type label', async () => {
    h.getAll.mockResolvedValue({
      data: {
        unread_count: 1,
        notifications: [{
          _id: 'n1',
          type: 'missed_dose',
          title: 'A dose was not confirmed',
          message: 'The camera did not see the 2:00 PM Panadol taken.',
          is_read: false,
          createdAt: '2026-12-16T14:30:00.000Z',
        }],
      },
    });

    renderPage();

    expect(await screen.findByText('A dose was not confirmed')).toBeInTheDocument();
    expect(
      screen.getByText('The camera did not see the 2:00 PM Panadol taken.'),
    ).toBeInTheDocument();
    // typeConfig maps missed_dose -> the "Missed Dose" label chip.
    expect(screen.getByText('Missed Dose')).toBeInTheDocument();
  });
});
