import {
  startCamera,
  stopCamera,
  captureStill,
  runBurst,
} from './camera.js';
import { setupOverlayResize, syncCanvasSize } from './overlay.js';
import { createCalibrationController } from './calibration.js';
import { createMeasurementController } from './measurement.js';
import {
  composePngWithScaleBar,
  timestampFilename,
  saveBlobToDirectory,
  pickSaveDirectory,
} from './export.js';

const previewArea = document.getElementById('preview-area');
const video = document.getElementById('preview');
const overlay = document.getElementById('overlay');
const errorOverlay = document.getElementById('error-overlay');
const redFlash = document.getElementById('red-flash');

const btnStart = document.getElementById('btn-start-camera');
const btnCalibrate = document.getElementById('btn-calibrate');
const btnCalibrationDone = document.getElementById('btn-calibration-done');
const btnCalibrationCancel = document.getElementById('btn-calibration-cancel');
const btnMeasure = document.getElementById('btn-measure');
const btnClearMeasurements = document.getElementById('btn-clear-measurements');
const btnCapture = document.getElementById('btn-capture');
const btnPickFolder = document.getElementById('btn-pick-folder');

const burstControls = document.getElementById('burst-controls');
const burstCountInput = document.getElementById('burst-count');
const burstIntervalInput = document.getElementById('burst-interval');
const modeRadios = document.querySelectorAll('input[name="capture-mode"]');

const calibrationDialog = document.getElementById('calibration-dialog');
const calibrationForm = document.getElementById('calibration-form');
const calibrationMmInput = document.getElementById('calibration-mm');
const calibrationDialogCancel = document.getElementById('calibration-dialog-cancel');

const kbdCapture = document.getElementById('kbd-capture');
const kbdCancelBurst = document.getElementById('kbd-cancel-burst');

/** @type {import('./camera.js').CameraHandle | null} */
let cameraHandle = null;

/** @type {FileSystemDirectoryHandle | null} */
let saveDirectoryHandle = null;

let burstCancelled = false;
let burstInProgress = false;

function showError(msg) {
  errorOverlay.textContent = msg;
  errorOverlay.classList.remove('hidden');
}

function hideError() {
  errorOverlay.classList.add('hidden');
  errorOverlay.textContent = '';
}

function flashRed() {
  redFlash.classList.remove('hidden');
  redFlash.classList.add('visible');
  requestAnimationFrame(() => {
    setTimeout(() => {
      redFlash.classList.remove('visible');
      redFlash.classList.add('hidden');
    }, 80);
  });
}

function redraw() {
  const ctx = overlay.getContext('2d');
  if (!ctx || !previewArea) return;
  syncCanvasSize(overlay, previewArea);
  ctx.clearRect(0, 0, overlay.clientWidth, overlay.clientHeight);
  calibration.draw(ctx);
  measurement.draw(ctx);
}

const calibration = createCalibrationController({
  container: previewArea,
  video,
  onStateChange: onCalibrationStateChange,
  onRedraw: redraw,
});

const measurement = createMeasurementController({
  container: previewArea,
  video,
  getPxPerMm: () => calibration.getPxPerMm(),
  onRedraw: redraw,
});

function onCalibrationStateChange() {
  const phase = calibration.getPhase();
  btnCalibrationDone.classList.toggle('hidden', phase !== 'adjusting');
  btnCalibrationCancel.classList.toggle('hidden', phase !== 'adjusting');
  btnCalibrate.disabled = phase === 'adjusting';
  btnMeasure.disabled = phase === 'adjusting';
  overlay.classList.toggle('calibration-cursor', phase === 'adjusting');
  updateMeasureButton();
  redraw();
}

function updateMeasureButton() {
  const phase = calibration.getPhase();
  const canMeasure = phase === 'calibrated';
  btnMeasure.disabled = !canMeasure || phase === 'adjusting';
  if (!canMeasure && measurement.isActive()) {
    measurement.setActive(false);
    overlay.classList.remove('measure-cursor');
  }
  btnClearMeasurements.disabled =
    !measurement.hasLines() && !measurement.isActive();
}

setupOverlayResize(overlay, previewArea, video, redraw);

btnStart.addEventListener('click', async () => {
  if (cameraHandle?.stream) {
    stopCamera(cameraHandle);
    cameraHandle = null;
    video.srcObject = null;
    btnStart.textContent = 'Start camera';
    hideError();
    return;
  }
  hideError();
  try {
    cameraHandle = await startCamera(video);
    btnStart.textContent = 'Stop camera';
    video.addEventListener(
      'loadeddata',
      () => {
        redraw();
      },
      { once: true }
    );
  } catch (e) {
    const msg =
      e && typeof e === 'object' && 'message' in e
        ? String(/** @type {{ message?: string }} */ (e).message)
        : 'Could not access camera';
    showError(msg);
  }
});

btnCalibrate.addEventListener('click', () => {
  if (!cameraHandle?.stream) {
    showError('Start the camera first.');
    return;
  }
  hideError();
  calibrationMmInput.value = String(
    Math.min(100, Math.max(1, parseInt(calibrationMmInput.value, 10) || 10))
  );
  calibrationDialog.showModal();
});

calibrationDialogCancel.addEventListener('click', () => {
  calibrationDialog.close();
});

calibrationForm.addEventListener('submit', (e) => {
  e.preventDefault();
  const mm = parseInt(calibrationMmInput.value, 10);
  calibrationDialog.close();
  calibration.startAdjusting(mm);
  redraw();
});

btnCalibrationDone.addEventListener('click', () => {
  calibration.finish();
  redraw();
});

btnCalibrationCancel.addEventListener('click', () => {
  calibration.cancel();
  redraw();
});

btnMeasure.addEventListener('click', () => {
  if (calibration.getPhase() !== 'calibrated') return;
  const next = !measurement.isActive();
  measurement.setActive(next);
  overlay.classList.toggle('measure-cursor', next);
  btnMeasure.textContent = next ? 'Measure (on)' : 'Measure';
  updateMeasureButton();
  redraw();
});

btnClearMeasurements.addEventListener('click', () => {
  measurement.clear();
  updateMeasureButton();
});

function parseBurstOptions() {
  let count = parseInt(burstCountInput.value, 10);
  let intervalSec = parseFloat(burstIntervalInput.value);
  if (Number.isNaN(count)) count = 5;
  if (Number.isNaN(intervalSec)) intervalSec = 0.2;
  count = Math.min(30, Math.max(1, count));
  intervalSec = Math.min(1, Math.max(0.1, intervalSec));
  burstCountInput.value = String(count);
  burstIntervalInput.value = String(intervalSec);
  return { count, intervalMs: Math.round(intervalSec * 1000) };
}

function isBurstMode() {
  const burst = document.querySelector(
    'input[name="capture-mode"]:checked'
  );
  return burst?.value === 'burst';
}

modeRadios.forEach((r) => {
  r.addEventListener('change', () => {
    burstControls.classList.toggle('hidden', !isBurstMode());
  });
});

burstControls.classList.toggle('hidden', !isBurstMode());

/**
 * @param {Blob} rawBlob
 */
async function exportCapture(rawBlob) {
  const px = calibration.getPxPerMm();
  const finalBlob = await composePngWithScaleBar(rawBlob, px);
  const name = timestampFilename();
  await saveBlobToDirectory(saveDirectoryHandle, finalBlob, name);
}

async function doCapture() {
  if (!cameraHandle?.stream || burstInProgress) return;
  hideError();

  if (isBurstMode()) {
    const { count, intervalMs } = parseBurstOptions();
    burstInProgress = true;
    burstCancelled = false;
    btnCapture.disabled = true;
    try {
      await runBurst(cameraHandle, video, {
        count,
        intervalMs,
        isCancelled: () => burstCancelled,
        onFrame: async (i, blob) => {
          flashRed();
          const px = calibration.getPxPerMm();
          const finalBlob = await composePngWithScaleBar(blob, px);
          const base = timestampFilename().replace(/\.png$/i, '');
          const name = `${base}_${String(i + 1).padStart(2, '0')}.png`;
          await saveBlobToDirectory(saveDirectoryHandle, finalBlob, name);
        },
      });
    } catch (e) {
      const msg =
        e && typeof e === 'object' && 'message' in e
          ? String(/** @type {{ message?: string }} */ (e).message)
          : 'Capture failed';
      showError(msg);
    } finally {
      burstInProgress = false;
      btnCapture.disabled = false;
    }
    return;
  }

  try {
    flashRed();
    const blob = await captureStill(cameraHandle, video);
    await exportCapture(blob);
  } catch (e) {
    const msg =
      e && typeof e === 'object' && 'message' in e
        ? String(/** @type {{ message?: string }} */ (e).message)
        : 'Capture failed';
    showError(msg);
  }
}

btnCapture.addEventListener('click', () => {
  void doCapture();
});

kbdCapture.addEventListener('click', () => {
  void doCapture();
});

kbdCancelBurst.addEventListener('click', () => {
  burstCancelled = true;
});

btnPickFolder.addEventListener('click', async () => {
  const h = await pickSaveDirectory();
  if (h) {
    saveDirectoryHandle = h;
  }
});

document.addEventListener('keydown', (e) => {
  if (e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement) {
    return;
  }
  if (e.code === 'Enter' || e.key === 'Enter') {
    e.preventDefault();
    kbdCapture.click();
  }
  if (e.code === 'Space' || e.key === ' ') {
    if (burstInProgress) {
      e.preventDefault();
      burstCancelled = true;
      kbdCancelBurst.click();
    }
  }
});

overlay.addEventListener('pointerdown', (e) => {
  if (calibration.getPhase() === 'adjusting') {
    calibration.onPointerDown(e);
  } else if (measurement.isActive()) {
    measurement.onPointerDown(e);
  }
});
overlay.addEventListener('pointermove', (e) => {
  if (calibration.getPhase() === 'adjusting') {
    calibration.onPointerMove(e);
  } else if (measurement.isActive()) {
    measurement.onPointerMove(e);
  }
});
overlay.addEventListener('pointerup', (e) => {
  if (calibration.getPhase() === 'adjusting') {
    calibration.onPointerUp(e);
  } else if (measurement.isActive()) {
    measurement.onPointerUp(e);
    updateMeasureButton();
  }
});
overlay.addEventListener('pointercancel', (e) => {
  if (calibration.getPhase() === 'adjusting') {
    calibration.onPointerUp(e);
  } else if (measurement.isActive()) {
    measurement.onPointerUp(e);
    updateMeasureButton();
  }
});

video.addEventListener('loadeddata', () => redraw());

updateMeasureButton();
redraw();
