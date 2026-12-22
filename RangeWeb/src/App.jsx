import React, { useEffect, useState, useSyncExternalStore } from 'react';
import DrivingRangeCanvas from './DrivingRangeCanvas';
import { getSession, subscribe } from './pitraxBridge';

export default function App() {
  const session = useSyncExternalStore(subscribe, getSession);
  const [pickedId, setPickedId] = useState(null);
  const [replayKey, setReplayKey] = useState(0);

  const latest = session.shots[0];
  const latestId = session.selectedId ?? latest?.id ?? null;
  // Include the newest shot's carry so a result that arrives in two messages
  // still jumps the range to the finished numbers.
  const latestKey = latest ? `${latest.id}:${latest.carry}:${latest.ballSpeed}:${latest.spin}` : '';
  useEffect(() => {
    setPickedId(latestId);
  }, [latestId, latestKey]);

  const shot = session.shots.find((s) => s.id === pickedId) ?? null;

  return (
    <DrivingRangeCanvas
      shots={session.shots}
      shot={shot}
      onSelectShot={setPickedId}
      replayKey={replayKey}
      onReplay={() => setReplayKey((k) => k + 1)}
      tracerColor={session.tracerColor}
    />
  );
}
