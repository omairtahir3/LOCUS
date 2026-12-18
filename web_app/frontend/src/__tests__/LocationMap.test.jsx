// Smoke tests for the location map component.
//
// react-leaflet needs a real sized DOM to lay tiles out, which jsdom does not
// give it, so the map primitives are stubbed to render their children (or
// nothing). That leaves the part this component owns and that actually matters
// to a caregiver: the coordinate read-out under the map and the Google Maps
// link, both of which are plain DOM. Also checks the no-fix fallback.
import { render, screen } from '@testing-library/react';
import { describe, it, expect, vi } from 'vitest';

vi.mock('react-leaflet', () => ({
  MapContainer: ({ children }) => <div data-testid="map">{children}</div>,
  TileLayer: () => null,
  Marker: ({ children }) => <>{children}</>,
  CircleMarker: ({ children }) => <>{children}</>,
  Tooltip: ({ children }) => <>{children}</>,
  useMap: () => ({ setView: vi.fn(), getZoom: () => 15 }),
}));

import LocationMap from '../components/LocationMap';

describe('LocationMap component', () => {
  it('shows the coordinates and a Google Maps link for a valid fix', () => {
    render(
      <LocationMap
        lat={31.5204}
        lng={74.3587}
        timestamp="2026-12-16T13:05:00.000Z"
        items={[]}
      />,
    );

    // Coordinates are printed to five decimals under the map.
    expect(screen.getByText(/31\.52040, 74\.35870/)).toBeInTheDocument();

    // The out-to-Google-Maps link carries the same lat,lng in its href.
    const link = screen.getByRole('link', { name: /see location in google maps/i });
    expect(link).toHaveAttribute(
      'href',
      'https://www.google.com/maps/search/?api=1&query=31.5204,74.3587',
    );
  });

  it('falls back to a message when the fix is not usable', () => {
    render(<LocationMap lat={undefined} lng={undefined} items={[]} />);

    expect(
      screen.getByText(/no usable gps fix to centre the map on/i),
    ).toBeInTheDocument();
    expect(screen.queryByTestId('map')).not.toBeInTheDocument();
  });
});
