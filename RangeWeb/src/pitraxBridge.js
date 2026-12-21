// Contract with TrackManWebRangeView.swift:
//   Swift -> JS: window.PITRAX.setSession({ shots: RangeWebShot[], selectedId, elevationFt, tracerColor })
//   JS -> Swift: webkit.messageHandlers.pitrax.postMessage('back')
//                webkit.messageHandlers.pitrax.postMessage({ type: 'elevation', feet })
//                webkit.messageHandlers.pitrax.postMessage({ type: 'tracerColor', color: '#rrggbb' })
// window.PITRAX must exist before the WebView finishes loading, so it is set at import time.

export const DEFAULT_TRACER_COLOR = '#00f0ff';
const HEX_COLOR = /^#[0-9a-f]{6}$/i;

const listeners = new Set();
let session = { shots: [], selectedId: null, elevationFt: 0, tracerColor: DEFAULT_TRACER_COLOR };

function notify() {
  listeners.forEach((listener) => listener());
}

export function getSession() {
  return session;
}

export function subscribe(listener) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

window.PITRAX = {
  setSession(payload) {
    session = {
      shots: Array.isArray(payload?.shots) ? payload.shots : [],
      selectedId: payload?.selectedId ?? null,
      elevationFt: Number(payload?.elevationFt) || 0,
      tracerColor: HEX_COLOR.test(payload?.tracerColor ?? '') ? payload.tracerColor : DEFAULT_TRACER_COLOR,
    };
    notify();
  },
};

export function sendBack() {
  window.webkit?.messageHandlers?.pitrax?.postMessage('back');
}

export function sendElevation(feet) {
  window.webkit?.messageHandlers?.pitrax?.postMessage({ type: 'elevation', feet });
}

// Applied locally right away; Swift saves it and echoes it back in the next session.
export function setTracerColor(color) {
  if (!HEX_COLOR.test(color)) return;
  session = { ...session, tracerColor: color.toLowerCase() };
  notify();
  window.webkit?.messageHandlers?.pitrax?.postMessage({ type: 'tracerColor', color: color.toLowerCase() });
}

export function hasRecordedFlight(shot) {
  if (!shot) return false;
  const carry = parseFloat(shot.carry);
  const ballSpeed = parseFloat(shot.ballSpeed);
  const clubSpeed = parseFloat(shot.clubSpeed);
  return carry > 0 && (ballSpeed > 0 || clubSpeed > 0);
}
