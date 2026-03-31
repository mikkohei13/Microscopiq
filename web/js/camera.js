/**
 * Camera: getUserMedia, optional ImageCapture, burst with cancellation.
 */

/**
 * @typedef {Object} CameraHandle
 * @property {MediaStream | null} stream
 * @property {ImageCapture | null} imageCapture
 */

/**
 * @param {HTMLVideoElement} video
 * @returns {Promise<CameraHandle>}
 */
export async function startCamera(video) {
  const stream = await navigator.mediaDevices.getUserMedia({
    audio: false,
    video: {
      facingMode: { ideal: 'environment' },
      width: { ideal: 1920 },
      height: { ideal: 1080 },
    },
  });
  video.srcObject = stream;
  await video.play().catch(() => {});

  const track = stream.getVideoTracks()[0];
  let imageCapture = null;
  if (track && 'ImageCapture' in window) {
    try {
      imageCapture = new ImageCapture(track);
    } catch {
      imageCapture = null;
    }
  }
  return { stream, imageCapture };
}

/**
 * @param {CameraHandle} handle
 */
export function stopCamera(handle) {
  if (handle.stream) {
    for (const t of handle.stream.getTracks()) {
      t.stop();
    }
    handle.stream = null;
  }
  handle.imageCapture = null;
}

/**
 * @param {CameraHandle} handle
 * @param {HTMLVideoElement} video
 * @returns {Promise<Blob>}
 */
export async function captureStill(handle, video) {
  if (handle.imageCapture) {
    try {
      const blob = await handle.imageCapture.takePhoto();
      if (blob && blob.size > 0) return blob;
    } catch {
      /* fall through */
    }
  }
  return captureStillFromVideoElement(video);
}

/**
 * @param {HTMLVideoElement} video
 * @returns {Promise<Blob>}
 */
export function captureStillFromVideoElement(video) {
  const w = video.videoWidth;
  const h = video.videoHeight;
  if (!w || !h) {
    return Promise.reject(new Error('Video not ready'));
  }
  const canvas = document.createElement('canvas');
  canvas.width = w;
  canvas.height = h;
  const ctx = canvas.getContext('2d');
  if (!ctx) return Promise.reject(new Error('Canvas unsupported'));
  ctx.drawImage(video, 0, 0, w, h);
  return new Promise((resolve, reject) => {
    canvas.toBlob(
      (blob) => {
        if (blob) resolve(blob);
        else reject(new Error('Could not encode image'));
      },
      'image/png',
      1
    );
  });
}

/**
 * @typedef {Object} BurstOptions
 * @property {number} count
 * @property {number} intervalMs
 * @property {() => boolean} isCancelled
 * @property {(index: number, blob: Blob) => void | Promise<void>} onFrame
 */

/**
 * @param {CameraHandle} handle
 * @param {HTMLVideoElement} video
 * @param {BurstOptions} options
 */
export async function runBurst(handle, video, options) {
  const { count, intervalMs, isCancelled, onFrame } = options;
  for (let i = 0; i < count; i++) {
    if (isCancelled()) break;
    const blob = await captureStill(handle, video);
    if (isCancelled()) break;
    await onFrame(i, blob);
    if (i < count - 1 && !isCancelled()) {
      await sleep(intervalMs);
    }
  }
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}
