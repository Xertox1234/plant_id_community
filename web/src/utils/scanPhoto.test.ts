import { describe, expect, it, vi } from 'vitest';
import { prepareScanPhoto, scaledSize, ScanPhotoUnreadable } from './scanPhoto';

describe('scaledSize', () => {
  it('scales a wide photo to 1080 wide', () => {
    expect(scaledSize(4032, 3024)).toEqual({ width: 1080, height: 810 });
  });
  it('never upscales', () => {
    expect(scaledSize(800, 600)).toEqual({ width: 800, height: 600 });
  });
  it('scales a portrait photo by width', () => {
    expect(scaledSize(3024, 4032)).toEqual({ width: 1080, height: 1440 });
  });
  it('never yields a zero dimension', () => {
    expect(scaledSize(5000, 1)).toEqual({ width: 1080, height: 1 });
  });
  it('rounds to integers', () => {
    const s = scaledSize(2000, 1001);
    expect(Number.isInteger(s.width)).toBe(true);
    expect(Number.isInteger(s.height)).toBe(true);
  });
});

describe('prepareScanPhoto', () => {
  const file = new File(['x'], 'p.jpg', { type: 'image/jpeg' });

  it('passes the scaled size to encode and returns its blob', async () => {
    const bmp = { width: 4032, height: 3024, close: vi.fn() } as unknown as ImageBitmap;
    const out = new Blob(['jpg'], { type: 'image/jpeg' });
    const decode = vi.fn().mockResolvedValue(bmp);
    const encode = vi.fn().mockResolvedValue(out);
    await expect(prepareScanPhoto(file, { decode, encode })).resolves.toBe(out);
    expect(encode).toHaveBeenCalledWith(bmp, 1080, 810);
    expect(bmp.close).toHaveBeenCalledTimes(1);
  });

  it('throws ScanPhotoUnreadable when decode rejects', async () => {
    const decode = vi.fn().mockRejectedValue(new Error('nope'));
    const encode = vi.fn();
    const err = await prepareScanPhoto(file, { decode, encode }).catch((e) => e);
    expect(err).toBeInstanceOf(ScanPhotoUnreadable);
    expect(err.message).toBe("This photo can't be read. Try a JPEG or PNG.");
    expect(encode).not.toHaveBeenCalled();
  });

  it('throws ScanPhotoUnreadable when encode rejects', async () => {
    const bmp = { width: 10, height: 10, close: vi.fn() } as unknown as ImageBitmap;
    const decode = vi.fn().mockResolvedValue(bmp);
    const encode = vi.fn().mockRejectedValue(new Error('boom'));
    await expect(prepareScanPhoto(file, { decode, encode })).rejects.toBeInstanceOf(
      ScanPhotoUnreadable
    );
    expect(bmp.close).toHaveBeenCalledTimes(1);
  });
});
