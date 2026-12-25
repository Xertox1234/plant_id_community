import { afterEach, expect, it, vi } from 'vitest';
import { newIdempotencyKey } from './idempotencyKey';

afterEach(() => vi.unstubAllGlobals());

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

// The events API refuses a key that is not a UUID.
it('is a UUID where randomUUID is missing, as on an insecure origin', () => {
  const real = globalThis.crypto;
  vi.stubGlobal('crypto', { getRandomValues: real.getRandomValues.bind(real) });
  const key = newIdempotencyKey();
  expect(key).toMatch(UUID);
  expect(newIdempotencyKey()).not.toBe(key);
});
