/**
 * On-screen measurement lines (green) with mm labels when calibrated.
 */

import {
  clientToNormalized,
  normDistanceToSourcePixels,
  normalizedToClientPixels,
} from './overlay.js';

/**
 * @typedef {{ nx1: number, ny1: number, nx2: number, ny2: number }} NormSegment
 */

export function createMeasurementController(options) {
  const { container, video, getPxPerMm, onRedraw } = options;

  /** @type {NormSegment[]} */
  let lines = [];
  let active = false;
  /** @type {NormSegment | null} */
  let draft = null;

  function setActive(on) {
    active = on;
    if (!on) draft = null;
  }

  function isActive() {
    return active;
  }

  function clear() {
    lines = [];
    draft = null;
    if (typeof onRedraw === 'function') onRedraw();
  }

  /**
   * @param {PointerEvent} e
   */
  function onPointerDown(e) {
    if (!active) return;
    const { nx, ny, inside } = clientToNormalized(
      e.clientX,
      e.clientY,
      container,
      video
    );
    if (!inside) return;
    draft = { nx1: nx, ny1: ny, nx2: nx, ny2: ny };
    try {
      e.target.setPointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    e.preventDefault();
  }

  /**
   * @param {PointerEvent} e
   */
  function onPointerMove(e) {
    if (!active || !draft) return;
    const { nx, ny } = clientToNormalized(
      e.clientX,
      e.clientY,
      container,
      video
    );
    draft.nx2 = nx;
    draft.ny2 = ny;
    e.preventDefault();
    if (typeof onRedraw === 'function') onRedraw();
  }

  /**
   * @param {PointerEvent} e
   */
  function onPointerUp(e) {
    if (!active || !draft) return;
    const d = normDistanceToSourcePixels(
      draft.nx1,
      draft.ny1,
      draft.nx2,
      draft.ny2,
      video
    );
    if (d > 2) {
      lines.push({ ...draft });
    }
    draft = null;
    try {
      e.target.releasePointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    e.preventDefault();
    if (typeof onRedraw === 'function') onRedraw();
  }

  /**
   * @param {CanvasRenderingContext2D} ctx
   */
  function draw(ctx) {
    if (!active && lines.length === 0) return;

    const pxPerMm = typeof getPxPerMm === 'function' ? getPxPerMm() : null;

    const drawSegment = (seg, isDraft) => {
      const p1 = normalizedToClientPixels(seg.nx1, seg.ny1, container, video);
      const p2 = normalizedToClientPixels(seg.nx2, seg.ny2, container, video);
      ctx.save();
      ctx.strokeStyle = isDraft ? 'rgba(80, 220, 120, 0.7)' : '#4ade80';
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(p1.x, p1.y);
      ctx.lineTo(p2.x, p2.y);
      ctx.stroke();

      if (pxPerMm != null && pxPerMm > 0) {
        const srcPx = normDistanceToSourcePixels(
          seg.nx1,
          seg.ny1,
          seg.nx2,
          seg.ny2,
          video
        );
        const mm = srcPx / pxPerMm;
        const mx = (p1.x + p2.x) / 2;
        const my = (p1.y + p2.y) / 2;
        const label = `${mm.toFixed(2)} mm`;
        ctx.font = '13px system-ui, sans-serif';
        const pad = 4;
        const tw = ctx.measureText(label).width;
        ctx.fillStyle = 'rgba(0,0,0,0.65)';
        ctx.fillRect(mx - tw / 2 - pad, my - 20, tw + pad * 2, 18);
        ctx.fillStyle = '#b6f7c4';
        ctx.textAlign = 'center';
        ctx.fillText(label, mx, my - 7);
      }
      ctx.restore();
    };

    for (const seg of lines) {
      drawSegment(seg, false);
    }
    if (draft) {
      drawSegment(draft, true);
    }
  }

  return {
    setActive,
    isActive,
    clear,
    onPointerDown,
    onPointerMove,
    onPointerUp,
    draw,
    hasLines: () => lines.length > 0,
  };
}
