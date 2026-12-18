// Adds the jest-dom matchers (toBeInTheDocument, toHaveTextContent, ...) and
// clears the DOM and mock state between tests so one screen's render never
// bleeds into the next.
import '@testing-library/jest-dom/vitest';
import { afterEach, vi } from 'vitest';
import { cleanup } from '@testing-library/react';

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});
