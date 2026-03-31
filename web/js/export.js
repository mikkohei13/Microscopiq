/**
 * PNG export with optional ~1 mm scale bar; File System Access API + download fallback.
 */

/**
 * @param {CanvasRenderingContext2D} ctx
 * @param {number} width
 * @param {number} height
 * @param {number} pxPerMm
 */
export function drawScaleBarOnCanvas(ctx, width, height, pxPerMm) {
  const barLen = pxPerMm * 1;
  if (barLen < 4) return;
  const margin = Math.round(Math.min(width, height) * 0.02);
  const y = height - margin;
  const x0 = margin;
  const x1 = x0 + barLen;
  ctx.save();
  ctx.lineWidth = Math.max(2, Math.round(height / 400));
  ctx.strokeStyle = '#000';
  ctx.beginPath();
  ctx.moveTo(x0, y);
  ctx.lineTo(x1, y);
  ctx.stroke();
  ctx.strokeStyle = '#fff';
  ctx.lineWidth = Math.max(1, ctx.lineWidth - 1);
  ctx.beginPath();
  ctx.moveTo(x0, y);
  ctx.lineTo(x1, y);
  ctx.stroke();
  const fontSize = Math.max(12, Math.round(height / 80));
  ctx.fillStyle = '#fff';
  ctx.strokeStyle = '#000';
  ctx.lineWidth = 2;
  ctx.font = `${fontSize}px system-ui, sans-serif`;
  const text = '~1 mm';
  ctx.strokeText(text, x0, y - fontSize * 0.5);
  ctx.fillText(text, x0, y - fontSize * 0.5);
  ctx.restore();
}

/**
 * @param {Blob} imageBlob
 * @param {number | null} pxPerMm
 * @returns {Promise<Blob>}
 */
export async function composePngWithScaleBar(imageBlob, pxPerMm) {
  const bitmap = await createImageBitmap(imageBlob);
  const width = bitmap.width;
  const height = bitmap.height;
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('Canvas unsupported');
  ctx.drawImage(bitmap, 0, 0, width, height);
  bitmap.close();
  if (pxPerMm != null && pxPerMm > 0) {
    drawScaleBarOnCanvas(ctx, width, height, pxPerMm);
  }
  return new Promise((resolve, reject) => {
    canvas.toBlob(
      (b) => {
        if (b) resolve(b);
        else reject(new Error('PNG encode failed'));
      },
      'image/png',
      1
    );
  });
}

/**
 * @returns {string}
 */
export function timestampFilename() {
  const d = new Date();
  const pad = (n, l = 2) => String(n).padStart(l, '0');
  const yyyy = d.getFullYear();
  const MM = pad(d.getMonth() + 1);
  const dd = pad(d.getDate());
  const HH = pad(d.getHours());
  const mm = pad(d.getMinutes());
  const ss = pad(d.getSeconds());
  const SSS = pad(d.getMilliseconds(), 3);
  return `${yyyy}${MM}${dd}_${HH}${mm}${ss}_${SSS}.png`;
}

/**
 * @param {Blob} blob
 * @param {string} filename
 */
export function downloadBlob(blob, filename) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
}

/**
 * @param {FileSystemDirectoryHandle | null | undefined} dirHandle
 * @param {Blob} blob
 * @param {string} filename
 */
export async function saveBlobToDirectory(dirHandle, blob, filename) {
  if (!dirHandle || !dirHandle.getFileHandle) {
    downloadBlob(blob, filename);
    return false;
  }
  const fileHandle = await dirHandle.getFileHandle(filename, { create: true });
  const writable = await fileHandle.createWritable();
  await writable.write(blob);
  await writable.close();
  return true;
}

/**
 * @returns {Promise<FileSystemDirectoryHandle | null>}
 */
export async function pickSaveDirectory() {
  if (!('showDirectoryPicker' in window)) {
    return null;
  }
  try {
    return await window.showDirectoryPicker({ mode: 'readwrite' });
  } catch {
    return null;
  }
}
