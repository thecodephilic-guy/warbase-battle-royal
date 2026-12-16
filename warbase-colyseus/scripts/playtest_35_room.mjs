#!/usr/bin/env node
/**
 * Live 35-player single-room playtest for warbase-colyseus.
 *
 * Modes:
 *   1. Standalone (default): launches local warbase-colyseus, spawns 35 players
 *      into a single BattleRoom, simulates full combat/grenades/missiles/smoke/chat/respawns,
 *      verifies client & /internal/metrics invariants, and exits 0 only with zero bugs.
 *   2. Swarm companion (--url http://... --room-id <id> --peers 34 --seconds 10):
 *      connects N active SDK fighters into an already-running BattleRoom alongside
 *      an external WarBaseAda / WarBaseCore client as player #35.
 */
import { spawn } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { performance } from 'node:perf_hooks';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const SERVER_DIR = path.resolve(SCRIPT_DIR, '..');
const require = createRequire(path.join(SERVER_DIR, 'package.json'));
const WebSocket = require('ws');
globalThis.WebSocket = WebSocket;
const { Client } = await import(path.join(SERVER_DIR, 'node_modules/@colyseus/sdk/build/index.mjs'));

function parseArgs(argv) {
  const opts = { url: '', roomId: '', peers: 35, seconds: 10, port: 19740 };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--url') opts.url = argv[++i];
    else if (a === '--room-id') opts.roomId = argv[++i];
    else if (a === '--peers') opts.peers = Number(argv[++i]);
    else if (a === '--seconds') opts.seconds = Number(argv[++i]);
    else if (a === '--port') opts.port = Number(argv[++i]);
  }
  return opts;
}

function entries(mapLike) {
  if (!mapLike) return [];
  if (typeof mapLike.entries === 'function') return Array.from(mapLike.entries());
  return Object.entries(mapLike);
}

async function waitForHealth(baseHttp) {
  const deadline = Date.now() + 15000;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(`${baseHttp}/healthcheck`);
      if (res.ok) {
        const json = await res.json();
        if (json.status === 'ok') return json;
      }
    } catch {}
    await sleep(150);
  }
  throw new Error('Server failed healthcheck');
}

async function fetchAdmissionToken(baseHttp) {
  const res = await fetch(`${baseHttp}/api/admission`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: '{}',
  });
  if (!res.ok) {
    throw new Error(`Admission failed ${res.status}: ${await res.text()}`);
  }
  const data = await res.json();
  return data.token;
}

const opts = parseArgs(process.argv.slice(2));
const standalone = !opts.url;
const OPS_TOKEN = 'playtest-ops-token';
let serverProc = null;
const serverLogs = [];
const serverErrors = [];

const baseHttp = standalone ? `http://127.0.0.1:${opts.port}` : opts.url.replace(/\/$/, '');

if (standalone) {
  serverProc = spawn('node', [path.join(SERVER_DIR, 'dist/index.js')], {
    cwd: SERVER_DIR,
    env: {
      ...process.env,
      HOST: '127.0.0.1',
      PORT: String(opts.port),
      NODE_ENV: 'test',
      OPS_METRICS_TOKEN: OPS_TOKEN,
      ADMISSION_ISSUE_PER_CALLER_PER_MINUTE: '500',
      ADMISSION_ISSUE_GLOBAL_PER_MINUTE: '1000',
      ADMISSION_PLAYER_JOINS_PER_MINUTE: '500',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  serverProc.stdout.on('data', (d) => serverLogs.push(d.toString('utf8')));
  serverProc.stderr.on('data', (d) => serverErrors.push(d.toString('utf8')));
}

try {
  const health = await waitForHealth(baseHttp);
  let targetRoomName = opts.roomId;

  if (!targetRoomName) {
    const creatorToken = await fetchAdmissionToken(baseHttp);
    const createRes = await fetch(`${baseHttp}/api/rooms`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${creatorToken}`,
      },
      body: JSON.stringify({
        name: '35P Verification Arena',
        map: 'industrial',
        mode: 'CONQUEST',
        timeOfDay: 'noon',
      }),
    });
    if (!createRes.ok) {
      throw new Error(`POST /api/rooms failed ${createRes.status}: ${await createRes.text()}`);
    }
    const created = await createRes.json();
    targetRoomName = created.room_id;
  }

  const chassisList = ['heli', 'wheels', 'tracked', 'heli', 'wing'];
  const weaponsList = ['ak47', 'm4', 'saw', 'm2010', 'aim9', 'pistol'];

  const peers = [];
  const bugs = [];
  const telemetry = {
    joinedCount: 0,
    uniqueRoomIds: new Set(),
    stateUpdates: 0,
    maxPlayersSeen: 0,
    maxHumansSeen: 0,
    disconnects: [],
    roomErrors: [],
    nonFinitePositions: [],
    eliminationsObserved: 0,
    hitsObserved: 0,
    fireBroadcastsObserved: 0,
    explosionsObserved: 0,
    chatObserved: 0,
    projectilesSeen: 0,
    respawnsSent: 0,
    objectivesCapturedOrContested: false,
  };

  for (let batchStart = 0; batchStart < opts.peers; batchStart += 7) {
    const batch = [];
    for (let i = batchStart; i < Math.min(opts.peers, batchStart + 7); i++) {
      const username = `P35_${String(i + 1).padStart(2, '0')}`;
      const chassis = chassisList[i % chassisList.length];
      batch.push((async () => {
        const token = await fetchAdmissionToken(baseHttp);
        const client = new Client(baseHttp);
        const res = await fetch(`${baseHttp}/matchmake/joinOrCreate/battle`, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({
            protocol_version: health.game_protocol,
            room: targetRoomName,
            username,
            map: 'industrial',
            mode: 'CONQUEST',
            time_of_day: 'noon',
            chassis,
          }),
        });
        if (!res.ok) {
          throw new Error(`Matchmake failed for ${username} (${res.status}): ${await res.text()}`);
        }
        const reservation = await res.json();
        const room = await client.consumeSeatReservation(reservation);
        telemetry.joinedCount += 1;
        telemetry.uniqueRoomIds.add(room.roomId);

        const input = room.input({ mode: 'reliable' });
        const peer = {
          index: i,
          username,
          chassis,
          room,
          input,
          shotId: 0,
          yaw: 0,
          pitch: 0,
          deadSeen: false,
          weaponIdx: i % 4 === 0 ? 4 : (i % weaponsList.length),
          smokeSent: false,
          grenadeSent: false,
          closing: false,
        };

        room.send('loadout', {
          primary: weaponsList[peer.weaponIdx],
          secondary: 'aim9',
          tertiary: 'm2010',
          throwable: i % 2 === 0 ? 'frag' : 'impact',
          chassis,
        });

        room.onError((code, msg) => {
          telemetry.roomErrors.push({ username, code, msg });
        });
        room.onLeave((code, reason) => {
          if (!peer.closing) {
            telemetry.disconnects.push({ username, code, reason: String(reason ?? '') });
          }
        });
        for (const ev of [
          'identity', 'missile_launch', 'missile_impact', 'missile_lock', 'missile_lock_break',
          'reload', 'switch', 'grenade', 'damage', 'offhand_ammo', 'kill_confirmed', 'respawn',
          'smoke_screen', 'grenade_rejected', 'chat_history'
        ]) {
          room.onMessage(ev, () => {});
        }
        room.onMessage('fire', () => { if (i === 0) telemetry.fireBroadcastsObserved += 1; });
        room.onMessage('hit_confirmed', () => { telemetry.hitsObserved += 1; });
        room.onMessage('hit', () => { telemetry.hitsObserved += 1; });
        room.onMessage('elimination', () => { if (i === 0) telemetry.eliminationsObserved += 1; });
        room.onMessage('explosion', () => { if (i === 0) telemetry.explosionsObserved += 1; });
        room.onMessage('chat', () => { if (i === 0) telemetry.chatObserved += 1; });
        if (i === 0) {
          room.onStateChange((state) => {
            telemetry.stateUpdates += 1;
            const pls = entries(state.players);
            telemetry.maxPlayersSeen = Math.max(telemetry.maxPlayersSeen, pls.length);
            telemetry.maxHumansSeen = Math.max(telemetry.maxHumansSeen, pls.filter(([, p]) => !p.is_bot).length);
            telemetry.projectilesSeen = Math.max(telemetry.projectilesSeen, entries(state.projectiles).length);
            for (const [, obj] of entries(state.objectives)) {
              if (Number(obj.progress) > 0.01 || (obj.owner && obj.owner !== '')) {
                telemetry.objectivesCapturedOrContested = true;
              }
            }
            for (const [name, p] of pls) {
              if (![p.x, p.y, p.z, p.vx, p.vy, p.vz, p.yaw, p.pitch].every((n) => Number.isFinite(Number(n ?? 0)))) {
                telemetry.nonFinitePositions.push({ name, x: p.x, y: p.y, z: p.z });
              }
            }
          });
        }
        peers.push(peer);
      })());
    }
    await Promise.all(batch);
  }

  process.stdout.write(`SWARM_CONNECTED=${peers.length} ROOM=${[...telemetry.uniqueRoomIds].join(',')}\n`);

  const syncDeadline = Date.now() + 8000;
  while (Date.now() < syncDeadline && telemetry.maxHumansSeen < opts.peers) {
    await sleep(100);
  }

  const startAt = performance.now();
  let tick = 0;
  while ((performance.now() - startAt) < opts.seconds * 1000) {
    tick += 1;
    const t = tick * 0.05;
    for (const p of peers) {
      if (p.room.leaveCode !== undefined) continue;
      const localState = p.room.state?.players?.get?.(p.username);
      if (!localState) continue;

      if (localState.is_dead && !p.deadSeen) {
        p.deadSeen = true;
        telemetry.respawnsSent += 1;
        p.room.send('respawn', {
          primary: weaponsList[p.weaponIdx],
          secondary: 'aim9',
          tertiary: 'm2010',
          throwable: 'frag',
          chassis: p.chassis,
        });
      } else if (!localState.is_dead) {
        p.deadSeen = false;
      }

      const myPos = [Number(localState.x), Number(localState.y), Number(localState.z)];
      let nearest = null;
      let minDist = Infinity;
      for (const [name, other] of entries(p.room.state?.players)) {
        if (name === p.username || other.is_dead || other.team === localState.team) continue;
        const dx = Number(other.x) - myPos[0];
        const dy = Number(other.y) - myPos[1];
        const dz = Number(other.z) - myPos[2];
        const d = Math.hypot(dx, dy, dz);
        if (d > 0.5 && d < minDist) {
          minDist = d;
          nearest = { dx, dy, dz, d };
        }
      }

      p.yaw = nearest ? Math.atan2(-nearest.dx, -nearest.dz) : (((t * 0.4 + p.index * 0.3) % (Math.PI * 2)) - Math.PI);
      p.pitch = nearest ? -Math.asin(Math.max(-1, Math.min(1, nearest.dy / nearest.d))) : 0;

      p.input.data.move_x = Math.sin(t + p.index) * 0.25;
      p.input.data.move_y = (p.chassis === 'heli' || p.chassis === 'quad') ? 0.12 : 0;
      p.input.data.move_z = -0.85;
      p.input.data.yaw = p.yaw;
      p.input.data.pitch = p.pitch;
      p.input.data.sprint = 1;
      p.input.data.jump = p.chassis === 'heli' ? 1 : 0;
      p.input.data.vehicle_index = -1;
      p.input.data.vehicle_generation = 0;
      p.input.data.vehicle_throttle = 0;
      p.input.data.vehicle_steer = 0;
      p.input.data.vehicle_brake = 0;
      p.input.data.vehicle_gear = 1;
      p.input.send();

      if (nearest && (tick + p.index) % 6 === 0 && !localState.is_dead) {
        p.shotId += 1;
        p.room.send('fire', {
          origin: [myPos[0], myPos[1] + 0.9, myPos[2]],
          yaw: p.yaw,
          pitch: p.pitch,
          shot_id: p.shotId,
        });
      }
      if (!p.grenadeSent && tick > 25 + p.index && !localState.is_dead) {
        p.grenadeSent = true;
        p.room.send('grenade', {
          request_id: p.index + 1,
          pos: [myPos[0], myPos[1] + 1.0, myPos[2]],
          vel: [-Math.sin(p.yaw) * 8, 3.5, -Math.cos(p.yaw) * 8],
        });
      }
      if (!p.smokeSent && tick === 40 && (p.chassis === 'tracked' || p.chassis === 'heli') && !localState.is_dead) {
        p.smokeSent = true;
        p.room.send('deploy_smoke', {});
      }
      if (tick === 55 && p.index < 6) {
        p.room.send('chat', { channel: p.index % 2 === 0 ? 'ALL' : 'TEAM', text: `35P check from ${p.username}` });
      }
      if (tick % 70 === 0 && p.index % 6 === 0 && !localState.is_dead) {
        p.room.send('reload', {});
      }
    }
    await sleep(50);
  }

  let metrics = null;
  if (standalone) {
    const metricsRes = await fetch(`${baseHttp}/internal/metrics`, { headers: { Authorization: `Bearer ${OPS_TOKEN}` } });
    metrics = metricsRes.ok ? await metricsRes.json() : { error: metricsRes.status };
  }

  for (const p of peers) {
    p.closing = true;
    await p.room.leave();
  }
  await sleep(250);

  if (telemetry.uniqueRoomIds.size !== 1) bugs.push(`uniqueRoomIds=${telemetry.uniqueRoomIds.size}`);
  if (telemetry.maxHumansSeen < opts.peers) bugs.push(`maxHumansSeen=${telemetry.maxHumansSeen} < ${opts.peers}`);
  if (telemetry.disconnects.length > 0) bugs.push(`disconnects=${JSON.stringify(telemetry.disconnects)}`);
  if (telemetry.roomErrors.length > 0) bugs.push(`roomErrors=${JSON.stringify(telemetry.roomErrors)}`);
  if (telemetry.nonFinitePositions.length > 0) bugs.push(`nonFinite=${telemetry.nonFinitePositions.length}`);
  if (telemetry.fireBroadcastsObserved === 0) bugs.push('No fire broadcasts observed');
  if (telemetry.explosionsObserved === 0) bugs.push('No explosions observed');
  if (telemetry.chatObserved === 0) bugs.push('No chat messages observed');
  if (telemetry.hitsObserved === 0) bugs.push('No hits observed');
  if (metrics) {
    if (metrics.rooms?.clients !== opts.peers) bugs.push(`metrics.rooms.clients=${metrics.rooms?.clients}`);
    if (metrics.simulation?.active_room_aggregates?.over_budget_ticks > 0) bugs.push(`over_budget_ticks=${metrics.simulation.active_room_aggregates.over_budget_ticks}`);
    if (metrics.validation?.active_room_totals?.rejected_messages > 0) bugs.push(`rejected_messages=${metrics.validation.active_room_totals.rejected_messages}`);
    if (metrics.validation?.active_room_totals?.rate_limited_messages > 0) bugs.push(`rate_limited_messages=${metrics.validation.active_room_totals.rate_limited_messages}`);
  }

  console.log(JSON.stringify({
    peers: opts.peers,
    uniqueRoomIds: [...telemetry.uniqueRoomIds],
    stateUpdates: telemetry.stateUpdates,
    maxHumansSeen: telemetry.maxHumansSeen,
    maxPlayersSeen: telemetry.maxPlayersSeen,
    fireBroadcastsObserved: telemetry.fireBroadcastsObserved,
    hitsObserved: telemetry.hitsObserved,
    eliminationsObserved: telemetry.eliminationsObserved,
    explosionsObserved: telemetry.explosionsObserved,
    chatObserved: telemetry.chatObserved,
    respawnsSent: telemetry.respawnsSent,
    objectivesCapturedOrContested: telemetry.objectivesCapturedOrContested,
    disconnects: telemetry.disconnects.length,
    roomErrors: telemetry.roomErrors.length,
    nonFinitePositions: telemetry.nonFinitePositions.length,
    metrics: metrics ? {
      clients: metrics.rooms?.clients,
      average_tick_ms: metrics.simulation?.active_room_aggregates?.average_tick_ms,
      max_tick_ms: metrics.simulation?.active_room_aggregates?.max_tick_ms,
      over_budget_ticks: metrics.simulation?.active_room_aggregates?.over_budget_ticks,
      rejected_messages: metrics.validation?.active_room_totals?.rejected_messages,
      rate_limited_messages: metrics.validation?.active_room_totals?.rate_limited_messages,
      rss_mb: Math.round((metrics.process?.rss_bytes ?? 0) / (1024 * 1024)),
    } : undefined,
    bugs,
  }, null, 2));

  if (bugs.length > 0) {
    process.exitCode = 1;
  }
} finally {
  serverProc?.kill('SIGTERM');
}
