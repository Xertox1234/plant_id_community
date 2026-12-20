/** Re-encodes a chosen photo as a JPEG at most 1080 px wide, quality 0.85
 * (the phone's `maxWidth: 1080, imageQuality: 85`), so a 12 MB camera photo
 * fits the server's 10 MB cap and a HEIC becomes a JPEG where the browser
 * can decode it. */

export const SCAN_MAX_WIDTH = 1080;
const JPEG_QUALITY = 0.85;

export class ScanPhotoUnreadable extends Error {
  constructor() {
    super("This photo can't be read. Try a JPEG or PNG.");
    this.name = 'ScanPhotoUnreadable';
  }
}

export function scaledSize(
  width: number,
  height: number,
  maxWidth = SCAN_MAX_WIDTH
): { width: number; height: number } {
  if (width <= maxWidth) {
    return { width: Math.max(1, Math.round(width)), height: Math.max(1, Math.round(height)) };
  }
  const ratio = maxWidth / width;
  return { width: maxWidth, height: Math.max(1, Math.round(height * ratio)) };
}

export interface PhotoDeps {
  decode?: (f: Blob) => Promise<ImageBitmap>;
  encode?: (bmp: ImageBitmap, w: number, h: number) => Promise<Blob>;
}

const defaultDecode = (f: Blob): Promise<ImageBitmap> =>
  createImageBitmap(f, { imageOrientation: 'from-image' });

const defaultEncode = async (bmp: ImageBitmap, w: number, h: number): Promise<Blob> => {
  if (typeof OffscreenCanvas !== 'undefined') {
    const canvas = new OffscreenCanvas(w, h);
    const ctx = canvas.getContext('2d');
    if (!ctx) throw new Error('no 2d context');
    ctx.fillStyle = '#fff';
    ctx.fillRect(0, 0, w, h);
    ctx.drawImage(bmp, 0, 0, w, h);
    return canvas.convertToBlob({ type: 'image/jpeg', quality: JPEG_QUALITY });
  }
  const canvas = document.createElement('canvas');
  canvas.width = w;
  canvas.height = h;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('no 2d context');
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, w, h);
  ctx.drawImage(bmp, 0, 0, w, h);
  return new Promise<Blob>((resolve, reject) => {
    canvas.toBlob(
      (b) => (b ? resolve(b) : reject(new Error('encode failed'))),
      'image/jpeg',
      JPEG_QUALITY
    );
  });
};

export async function prepareScanPhoto(file: File, deps: PhotoDeps = {}): Promise<Blob> {
  const decode = deps.decode ?? defaultDecode;
  const encode = deps.encode ?? defaultEncode;
  let bmp: ImageBitmap | undefined;
  try {
    bmp = await decode(file);
    const { width, height } = scaledSize(bmp.width, bmp.height);
    return await encode(bmp, width, height);
  } catch {
    throw new ScanPhotoUnreadable();
  } finally {
    bmp?.close?.();
  }
}
