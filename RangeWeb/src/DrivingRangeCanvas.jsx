import React, { Component, Suspense, useEffect, useMemo, useRef, useState } from 'react';
import { Canvas, useFrame, useThree } from '@react-three/fiber';
import { OrbitControls, Environment, Sky, PerspectiveCamera, useGLTF } from '@react-three/drei';
import * as THREE from 'three';
import pineUrl from './assets/pine.glb?url';
import RangeGround, { groundHeight } from './RangeGround';
import TeeGrass from './TeeGrass';
import { DEFAULT_TRACER_COLOR, hasRecordedFlight, sendBack, sendElevation, setTracerColor } from './pitraxBridge';

// -------------------------------------------------------------
// 1. PHOTOREALISTIC TRACER RIBBON (TrackMan Style)
// -------------------------------------------------------------
const TRACER_SEGMENTS = 100;
const TRACER_RADIAL = 8;
const FLIGHT_SECONDS = 2.5;

function TrackmanTracer({ carryYds = 250, apexYds = 35, offlineYds = 0, color = DEFAULT_TRACER_COLOR }) {
  const progress = useRef(0);
  // A yard or less of curve reads as straight, so it gets no ground shadow.
  const showGroundShadow = Math.abs(offlineYds) > 1;

  const { points, tubeGeo, curtainGeo, shadowGeo } = useMemo(() => {
    const points = [];
    const groundPoints = [];
    for (let i = 0; i <= TRACER_SEGMENTS; i++) {
      const t = i / TRACER_SEGMENTS;
      const z = -t * carryYds;
      const y = Math.sin(t * Math.PI) * apexYds;
      const x = Math.pow(t, 1.4) * offlineYds;
      points.push(new THREE.Vector3(x, Math.max(0, y), z));
      groundPoints.push(new THREE.Vector3(x, groundHeight(x, z) + 0.2, z));
    }

    const curve = new THREE.CatmullRomCurve3(points);
    const tubeGeo = new THREE.TubeGeometry(curve, TRACER_SEGMENTS, 0.1, TRACER_RADIAL, false);

    const curtain = [];
    for (let i = 0; i < TRACER_SEGMENTS; i++) {
      const p1 = points[i];
      const p2 = points[i + 1];
      const g1 = groundPoints[i];
      const g2 = groundPoints[i + 1];
      curtain.push(p1.x, p1.y, p1.z, g1.x, g1.y, g1.z, p2.x, p2.y, p2.z);
      curtain.push(g1.x, g1.y, g1.z, g2.x, g2.y, g2.z, p2.x, p2.y, p2.z);
    }
    const curtainGeo = new THREE.BufferGeometry();
    curtainGeo.setAttribute('position', new THREE.Float32BufferAttribute(curtain, 3));

    let shadowGeo = null;
    if (Math.abs(offlineYds) > 1) {
      // Flat ribbon on the turf. Width grows with distance so perspective
      // doesn't turn the near end into a wedge, while the far curve stays visible.
      const ribbon = [];
      const side = (i) => {
        const prev = groundPoints[Math.max(0, i - 1)];
        const next = groundPoints[Math.min(TRACER_SEGMENTS, i + 1)];
        const dx = next.x - prev.x;
        const dz = next.z - prev.z;
        const len = Math.hypot(dx, dz) || 1;
        const dist = Math.max(12, 6 - groundPoints[i].z);
        const halfWidth = dist * 0.008;
        return { x: (-dz / len) * halfWidth, z: (dx / len) * halfWidth };
      };
      for (let i = 0; i < TRACER_SEGMENTS; i++) {
        const a = groundPoints[i];
        const b = groundPoints[i + 1];
        const sa = side(i);
        const sb = side(i + 1);
        ribbon.push(
          a.x + sa.x, a.y, a.z + sa.z,
          a.x - sa.x, a.y, a.z - sa.z,
          b.x + sb.x, b.y, b.z + sb.z,
          a.x - sa.x, a.y, a.z - sa.z,
          b.x - sb.x, b.y, b.z - sb.z,
          b.x + sb.x, b.y, b.z + sb.z
        );
      }
      shadowGeo = new THREE.BufferGeometry();
      shadowGeo.setAttribute('position', new THREE.Float32BufferAttribute(ribbon, 3));
      shadowGeo.setDrawRange(0, 0);
    }

    tubeGeo.setDrawRange(0, 0);
    curtainGeo.setDrawRange(0, 0);
    return { points, tubeGeo, curtainGeo, shadowGeo };
  }, [carryYds, apexYds, offlineYds]);

  useEffect(() => () => {
    tubeGeo.dispose();
    curtainGeo.dispose();
    shadowGeo?.dispose();
  }, [tubeGeo, curtainGeo, shadowGeo]);

  useFrame((_, delta) => {
    if (progress.current >= 1) return;
    progress.current = Math.min(1, progress.current + delta / FLIGHT_SECONDS);
    const drawn = Math.floor(progress.current * TRACER_SEGMENTS);
    tubeGeo.setDrawRange(0, drawn * TRACER_RADIAL * 6);
    curtainGeo.setDrawRange(0, drawn * 6);
    shadowGeo?.setDrawRange(0, drawn * 6);
  });

  const landing = points[points.length - 1];

  return (
    <group>
      <mesh geometry={tubeGeo}>
        <meshBasicMaterial color={color} transparent opacity={0.9} side={THREE.DoubleSide} toneMapped={false} />
      </mesh>
      <mesh geometry={curtainGeo}>
        <meshBasicMaterial color={color} transparent opacity={0.16} side={THREE.DoubleSide} depthWrite={false} toneMapped={false} />
      </mesh>
      {showGroundShadow && shadowGeo && (
        <mesh geometry={shadowGeo}>
          <meshBasicMaterial color="#06140c" transparent opacity={0.55} side={THREE.DoubleSide} depthWrite={false} toneMapped={false} />
        </mesh>
      )}
      <mesh rotation={[-Math.PI / 2, 0, 0]} position={[landing.x, 0.1, landing.z]}>
        <ringGeometry args={[1.0, 1.8, 32]} />
        <meshBasicMaterial color={color} transparent opacity={0.8} side={THREE.DoubleSide} toneMapped={false} />
      </mesh>
    </group>
  );
}

// -------------------------------------------------------------
// 2. TREES (ground and tee grass live in RangeGround.jsx / TeeGrass.jsx)
// -------------------------------------------------------------
// Quaternius pine (~7 units tall), one InstancedMesh per part (bark, needles).
function PineForest({ treeCount = 600 }) {
  const { scene } = useGLTF(pineUrl);
  const maxAnisotropy = useThree((state) => state.gl.capabilities.getMaxAnisotropy());

  const parts = useMemo(() => {
    scene.updateMatrixWorld(true);
    const found = [];
    scene.traverse((child) => {
      if (!child.isMesh) return;
      const material = child.material.clone();
      material.metalness = 0;
      [material.map, material.normalMap].forEach((texture) => {
        if (!texture) return;
        texture.anisotropy = maxAnisotropy;
        texture.needsUpdate = true;
      });
      if (material.transparent) {
        // Blended needles don't sort across hundreds of instances; cut them out instead.
        material.transparent = false;
        material.alphaTest = 0.5;
        material.depthWrite = true;
        material.side = THREE.DoubleSide;
      }
      found.push({ geometry: child.geometry, material, local: child.matrixWorld.clone() });
    });
    return found;
  }, [scene, maxAnisotropy]);

  const transforms = useMemo(() => {
    const dummy = new THREE.Object3D();
    const list = [];
    for (let i = 0; i < treeCount; i++) {
      const side = Math.random() > 0.5 ? 1 : -1;
      const x = (120 + Math.random() * 200) * side;
      const z = 50 - Math.random() * 900;
      const scale = 1.6 + Math.random() * 1.8;
      dummy.position.set(x, groundHeight(x, z) - 0.3, z);
      dummy.rotation.set(0, Math.random() * Math.PI * 2, 0);
      dummy.scale.set(scale, scale * (0.9 + Math.random() * 0.25), scale);
      dummy.updateMatrix();
      list.push({
        matrix: dummy.matrix.clone(),
        tint: new THREE.Color().setHSL(0.28 + Math.random() * 0.06, 0.25, 0.8 + Math.random() * 0.2),
      });
    }
    return list;
  }, [treeCount]);

  return (
    <group>
      {parts.map((part, index) => (
        <PineInstances key={index} part={part} transforms={transforms} />
      ))}
    </group>
  );
}

function PineInstances({ part, transforms }) {
  const ref = useRef();
  const gl = useThree((state) => state.gl);

  useEffect(() => {
    const matrix = new THREE.Matrix4();
    transforms.forEach((t, i) => {
      matrix.multiplyMatrices(t.matrix, part.local);
      ref.current.setMatrixAt(i, matrix);
      ref.current.setColorAt(i, t.tint);
    });
    ref.current.instanceMatrix.needsUpdate = true;
    if (ref.current.instanceColor) ref.current.instanceColor.needsUpdate = true;
    ref.current.computeBoundingSphere();
    gl.shadowMap.needsUpdate = true;
  }, [part, transforms, gl]);

  return (
    <instancedMesh
      ref={ref}
      args={[part.geometry, part.material, transforms.length]}
      castShadow
    />
  );
}

// Renders nothing if a loaded asset fails (e.g. the CDN HDRI while offline).
class OptionalBoundary extends Component {
  state = { failed: false };
  static getDerivedStateFromError() {
    return { failed: true };
  }
  render() {
    return this.state.failed ? null : this.props.children;
  }
}

// -------------------------------------------------------------
// 3. UI OVERLAYS (live data)
// -------------------------------------------------------------
const METRICS = [
  { key: 'carry', label: 'CARRY', unit: 'yds' },
  { key: 'total', label: 'TOTAL', unit: 'yds' },
  { key: 'curve', label: 'CURVE', unit: '' },
  { key: 'clubSpeed', label: 'CLUB SPEED', unit: 'mph' },
  { key: 'ballSpeed', label: 'BALL SPEED', unit: 'mph' },
  { key: 'smash', label: 'SMASH', unit: '' },
  { key: 'spin', label: 'SPIN RATE', unit: 'rpm' },
  { key: 'attack', label: 'ATTACK', unit: 'deg' },
  { key: 'path', label: 'CLUB PATH', unit: 'deg' },
  { key: 'faceToPath', label: 'FACE/PATH', unit: 'deg' },
];

const ELEVATION_PRESETS = [
  { label: 'Sea level', feet: 0 },
  { label: '1,000 ft', feet: 1000 },
  { label: '2,500 ft', feet: 2500 },
  { label: 'Denver 5,280 ft', feet: 5280 },
  { label: '7,500 ft', feet: 7500 },
];
const MAX_ELEVATION_FT = 10000;

const TRACER_COLORS = [
  { label: 'Cyan', color: DEFAULT_TRACER_COLOR },
  { label: 'Red', color: '#ff3b30' },
  { label: 'Orange', color: '#ff9500' },
  { label: 'Yellow', color: '#ffd60a' },
  { label: 'Green', color: '#34c759' },
  { label: 'Blue', color: '#0a84ff' },
  { label: 'Purple', color: '#bf5af2' },
  { label: 'Pink', color: '#ff2d92' },
  { label: 'White', color: '#ffffff' },
];

// Standard atmosphere, same formula as BallFlightModel.swift.
function airThinnerPercent(feet) {
  const ratio = Math.pow(1 - 2.25577e-5 * feet * 0.3048, 4.2559);
  return Math.round((1 - ratio) * 100);
}

function SettingsPanel({ elevationFt, tracerColor, onClose }) {
  const [feet, setFeet] = useState(elevationFt);
  const sendTimer = useRef(null);
  const pending = useRef(null);

  const flush = () => {
    clearTimeout(sendTimer.current);
    if (pending.current !== null) sendElevation(pending.current);
    pending.current = null;
  };

  useEffect(() => flush, []);

  const choose = (value, immediate = false) => {
    setFeet(value);
    pending.current = value;
    clearTimeout(sendTimer.current);
    if (immediate) flush();
    else sendTimer.current = setTimeout(flush, 200);
  };

  const thinner = airThinnerPercent(feet);

  return (
    <>
      <div className="absolute inset-0 z-30" onClick={onClose} />
      <div className="absolute top-12 right-[max(env(safe-area-inset-right),0.75rem)] z-40 w-72 rounded-xl bg-black/85 backdrop-blur-md border border-white/15 p-3 text-white text-xs shadow-xl">
        <div className="flex items-center justify-between mb-2">
          <span className="font-bold tracking-widest text-gray-300">RANGE SETTINGS</span>
          <button onClick={onClose} className="px-2 py-0.5 rounded bg-white/10 text-cyan-300 font-semibold active:opacity-60">
            Done
          </button>
        </div>

        <div className="flex items-baseline justify-between">
          <span className="text-gray-400 font-bold tracking-wider">ELEVATION</span>
          <span className="text-lg font-extrabold font-mono">{feet.toLocaleString()} ft</span>
        </div>
        <input
          type="range"
          min={0}
          max={MAX_ELEVATION_FT}
          step={10}
          value={feet}
          onChange={(e) => choose(Number(e.target.value))}
          className="w-full my-2 accent-cyan-400"
        />
        <div className="flex flex-wrap gap-1.5">
          {ELEVATION_PRESETS.map((p) => (
            <button
              key={p.feet}
              onClick={() => choose(p.feet, true)}
              className={`px-2 py-1 rounded border ${feet === p.feet ? 'bg-cyan-400/20 border-cyan-400/80 text-cyan-200' : 'bg-white/5 border-white/10 text-gray-300'}`}
            >
              {p.label}
            </button>
          ))}
        </div>
        <p className="mt-2 text-[10px] leading-snug text-gray-400">
          {thinner > 0 ? `Air is about ${thinner}% thinner than at sea level, so shots carry farther.` : 'Standard sea-level air.'}{' '}
          Carry for every shot is recalculated.
        </p>

        <div className="mt-3 pt-3 border-t border-white/10">
          <div className="flex items-center justify-between mb-2">
            <span className="text-gray-400 font-bold tracking-wider">TRACER COLOR</span>
            <span className="h-1.5 w-10 rounded-full" style={{ backgroundColor: tracerColor }} />
          </div>
          <div className="flex items-center gap-1.5">
            {TRACER_COLORS.map((c) => {
              const selected = tracerColor.toLowerCase() === c.color;
              return (
                <button
                  key={c.color}
                  onClick={() => setTracerColor(c.color)}
                  aria-label={c.label}
                  title={c.label}
                  className={`h-5 w-5 shrink-0 rounded-full border-2 ${selected ? 'border-white scale-125' : 'border-white/20'} active:opacity-60`}
                  style={{ backgroundColor: c.color }}
                />
              );
            })}
            <label
              title="Custom color"
              className="relative h-5 w-5 shrink-0 rounded-full border-2 border-white/20 overflow-hidden cursor-pointer"
              style={{ background: 'conic-gradient(red, yellow, lime, cyan, blue, magenta, red)' }}
            >
              <input
                type="color"
                value={tracerColor}
                onChange={(e) => setTracerColor(e.target.value)}
                aria-label="Custom color"
                className="absolute inset-0 opacity-0 cursor-pointer"
              />
            </label>
          </div>
        </div>
      </div>
    </>
  );
}

function TopBar({ shots, shot, onSelectShot, onReplay, onOpenSettings }) {
  return (
    <div className="absolute top-0 left-0 right-0 z-20 flex items-center gap-3 bg-black/70 backdrop-blur-md border-b border-white/10 h-11 pr-[max(env(safe-area-inset-right),0.75rem)] pl-[max(env(safe-area-inset-left),0.75rem)] text-xs">
      <button onClick={sendBack} className="flex items-center gap-1.5 font-bold tracking-wider text-white active:opacity-60 shrink-0">
        <span className="text-gray-400 text-sm">‹‹</span>
        BACK
      </button>
      <div className="h-4 w-px bg-white/20 shrink-0" />
      <span className="font-bold tracking-widest text-gray-300 shrink-0">SHOT ANALYSIS</span>

      <div className="flex-1 flex items-center gap-1.5 overflow-x-auto min-w-0 no-scrollbar">
        {shots.map((s) => {
          const selected = shot && s.id === shot.id;
          return (
            <button
              key={s.id}
              onClick={() => onSelectShot(s.id)}
              className={`shrink-0 px-2 py-1 rounded border font-mono ${selected ? 'bg-cyan-400/20 border-cyan-400/80 text-cyan-200' : 'bg-white/5 border-white/10 text-gray-300'}`}
            >
              #{s.id} <span className="font-bold">{s.carry}</span>
            </button>
          );
        })}
      </div>

      {shot && hasRecordedFlight(shot) && (
        <button onClick={onReplay} className="shrink-0 px-2.5 py-1 rounded bg-white/10 border border-white/10 text-cyan-300 font-semibold active:opacity-60">
          ▶ Replay
        </button>
      )}
      <button
        onClick={onOpenSettings}
        aria-label="Settings"
        className="shrink-0 flex items-center gap-1.5 px-2.5 py-1 rounded bg-white/10 border border-white/10 text-gray-200 font-semibold active:opacity-60"
      >
        <svg viewBox="0 0 24 24" className="w-4 h-4 fill-none stroke-current" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <circle cx="12" cy="12" r="3" />
          <path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09a1.65 1.65 0 0 0-1.08-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09a1.65 1.65 0 0 0 1.51-1.08 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z" />
        </svg>
        Settings
      </button>
    </div>
  );
}

function StatsBanner({ shot }) {
  return (
    <div className="absolute bottom-0 left-0 right-0 z-20 bg-black/80 backdrop-blur-md text-white border-t border-white/10 grid grid-cols-10 divide-x divide-white/10 py-2 pl-[env(safe-area-inset-left)] pr-[env(safe-area-inset-right)] pb-[max(env(safe-area-inset-bottom),0.5rem)]">
      {METRICS.map((m) => (
        <div key={m.key} className="flex flex-col items-center justify-center min-w-0 px-0.5 text-center">
          <div className="text-[8px] sm:text-[10px] text-gray-400 uppercase tracking-wider font-bold whitespace-nowrap overflow-hidden text-ellipsis max-w-full">
            {m.label}
          </div>
          <div className="text-base sm:text-xl lg:text-3xl font-extrabold text-white leading-tight whitespace-nowrap">
            {shot ? shot[m.key] ?? '—' : '—'}
          </div>
          {m.unit && <div className="text-[9px] sm:text-[10px] text-gray-400 leading-none">{m.unit}</div>}
        </div>
      ))}
    </div>
  );
}

// -------------------------------------------------------------
// 4. MAIN 3D CANVAS WITH ENVIRONMENT LIGHTING & REALISM
// -------------------------------------------------------------
export default function DrivingRangeCanvas({ shots = [], shot = null, onSelectShot, replayKey = 0, onReplay, elevationFt = 0, tracerColor = DEFAULT_TRACER_COLOR }) {
  const showFlight = hasRecordedFlight(shot);
  const [settingsOpen, setSettingsOpen] = useState(false);

  return (
    <div className="w-full h-screen bg-black relative">
      <Canvas
        dpr={[1, 2]}
        shadows
        gl={{ 
          antialias: true, 
          toneMapping: THREE.ACESFilmicToneMapping, // Photorealistic color processing
          toneMappingExposure: 1.1 
        }}
        onCreated={({ gl }) => {
          // Everything that casts a shadow is static; re-render the map only when trees change.
          gl.shadowMap.autoUpdate = false;
          gl.shadowMap.needsUpdate = true;
        }}
      >
        {/* Wide enough that the tee start (above the stats bar) and a ~40 yd apex (below the top bar)
            both stay on screen in landscape; aimed about 5° up. */}
        <PerspectiveCamera makeDefault position={[0, 2.5, 12]} fov={62} far={3000} />
        <OrbitControls
          target={[0, 6.2, -30]}
          enableRotate={false}
          enablePan={false}
          enableZoom={false}
        />

        {/* Photorealistic Atmospheric Sky & Lighting */}
        <Sky sunPosition={[100, 20, 100]} turbidity={0.1} rayleigh={0.5} mieCoefficient={0.005} />
        <fogExp2 attach="fog" args={['#9cc1dd', 0.0016]} />
        <ambientLight intensity={0.7} />
        <directionalLight
          position={[300, 600, 300]}
          intensity={1.5}
          castShadow
          shadow-mapSize={[4096, 4096]}
          shadow-camera-left={-900}
          shadow-camera-right={900}
          shadow-camera-top={900}
          shadow-camera-bottom={-900}
          shadow-camera-near={1}
          shadow-camera-far={2000}
          shadow-bias={-0.0004}
          shadow-normalBias={0.3}
        />

        {/* Real HDRI Environmental Reflection map */}
        <OptionalBoundary>
          <Suspense fallback={null}>
            <Environment preset="park" background={false} />
          </Suspense>
        </OptionalBoundary>

        {/* Range Terrain & Ball Path */}
        <RangeGround />
        <TeeGrass />
        <OptionalBoundary>
          <Suspense fallback={null}>
            <PineForest />
          </Suspense>
        </OptionalBoundary>
        {showFlight && (
          <TrackmanTracer
            key={`${shot.id}-${shot.carry}-${replayKey}`}
            carryYds={parseFloat(shot.carry)}
            apexYds={Number(shot.apexYds) || 25}
            offlineYds={(Number(shot.offlineFt) || 0) / 3}
            color={tracerColor}
          />
        )}
      </Canvas>

      <TopBar shots={shots} shot={shot} onSelectShot={onSelectShot} onReplay={onReplay} onOpenSettings={() => setSettingsOpen(true)} />
      {settingsOpen && (
        <SettingsPanel elevationFt={elevationFt} tracerColor={tracerColor} onClose={() => setSettingsOpen(false)} />
      )}

      {!showFlight && (
        <div className="absolute top-16 left-1/2 -translate-x-1/2 z-10 px-3 py-1.5 rounded-full bg-black/60 border border-white/10 text-xs text-gray-300 tracking-wide">
          Waiting for shot…
        </div>
      )}

      {/* TrackMan UI Banner Overlay */}
      <StatsBanner shot={shot} />
    </div>
  );
}
