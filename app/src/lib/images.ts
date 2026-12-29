import { supabase } from './supabase';

/** The public Storage bucket of the course site (created by migration 18 on Supabase). */
export const IMAGE_BUCKET = 'course-images';
const OK_TYPES = ['image/jpeg', 'image/png', 'image/webp'];

/** The web address of a stored image (the bucket is public). */
export function imageUrl(path: string | null | undefined): string | null {
  if (!path) return null;
  return supabase.storage.from(IMAGE_BUCKET).getPublicUrl(path).data.publicUrl;
}

/** Makes a photo at most `max` pixels wide/high and saves it as WEBP (smaller files, faster site). */
async function shrink(file: File, max = 1600): Promise<Blob> {
  const bmp = await createImageBitmap(file);
  const scale = Math.min(1, max / Math.max(bmp.width, bmp.height));
  const canvas = document.createElement('canvas');
  canvas.width = Math.round(bmp.width * scale);
  canvas.height = Math.round(bmp.height * scale);
  canvas.getContext('2d')!.drawImage(bmp, 0, 0, canvas.width, canvas.height);
  bmp.close();
  return new Promise((ok, fail) => canvas.toBlob((b) => (b ? ok(b) : fail(new Error('image'))), 'image/webp', 0.85));
}

/** Uploads one image for a course. Returns the stored path, or an error code / message. */
export async function uploadCourseImage(contentId: number, file: File): Promise<{ path: string } | { error: string; type?: true }> {
  if (!OK_TYPES.includes(file.type)) return { error: 'type', type: true };
  let blob: Blob;
  try { blob = await shrink(file); } catch { return { error: 'type', type: true }; }
  const path = `${contentId}/${crypto.randomUUID()}.webp`;
  const { error } = await supabase.storage.from(IMAGE_BUCKET).upload(path, blob, { contentType: 'image/webp', cacheControl: '31536000' });
  return error ? { error: error.message } : { path };
}
