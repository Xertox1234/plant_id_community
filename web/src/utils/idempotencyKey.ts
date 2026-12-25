/**
 * A fresh Idempotency-Key, a version 4 UUID: the events API refuses anything
 * else. `randomUUID` is unavailable on insecure origins and in some test DOMs,
 * which still have `getRandomValues`.
 */
export function newIdempotencyKey(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID();
  }
  const bytes = Array.from(randomBytes());
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = bytes.map((byte) => byte.toString(16).padStart(2, '0')).join('');
  return hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, '$1-$2-$3-$4-$5');
}

function randomBytes(): Uint8Array {
  if (typeof crypto !== 'undefined') return crypto.getRandomValues(new Uint8Array(16));
  return Uint8Array.from({ length: 16 }, () => Math.floor(Math.random() * 256));
}
