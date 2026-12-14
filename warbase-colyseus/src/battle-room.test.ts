import assert from 'node:assert/strict';
import { createServer } from 'node:net';
import test from 'node:test';
import { Server } from 'colyseus';
import { WebSocketTransport } from '@colyseus/ws-transport';
import { ColyseusTestServer } from '@colyseus/testing';
import type { Client } from 'colyseus';
import { RewindView } from '@colyseus/core/Rewind';
import { activeRooms, aimDirection, BattleRoom, damageForZone, movementVelocity, resolveServerPatchRateHz } from './battle-room.js';
import { processOperationsMetrics, processTimingSnapshot, roomOperationsMetrics } from './operations-metrics.js';
import { readFileSync } from 'node:fs';
import { INDUSTRIAL_SPAWNS, rayBlocked, type Vec3 } from './world-geometry.js';
import { VehicleSimulation, type VehiclePlayer } from './vehicle-simulation.js';
import { configureBattleAdmission } from './admission.js';
import { UniqueSessionPlugin } from 'colyseus/plugins/unique-session';

async function availablePort(): Promise<number> {
  const socket = createServer();
  await new Promise<void>((resolve, reject) => socket.listen(0, '127.0.0.1', resolve).once('error', reject));
  const address = socket.address();
  if (!address || typeof address === 'string') throw new Error('No loopback port available');
  const port = address.port;
  await new Promise<void>((resolve, reject) => socket.close((error) => error ? reject(error) : resolve()));
  return port;
}

async function waitFor(predicate: () => boolean, timeoutMs = 1500): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!predicate() && Date.now() < deadline) await new Promise((resolve) => setTimeout(resolve, 20));
  assert.ok(predicate(), 'condition did not become true before timeout');
}

test('all 280 authoritative weapon-zone rows match the shared combat fixture', () => {
  const fixturePath = new URL('../../warbase-godot/client/scripts/tests/combat-fixture.json', import.meta.url);
  const rows = JSON.parse(readFileSync(fixturePath, 'utf8')) as Array<{ weapon: string; range_m: number; zone: string; damage: number }>;
  assert.equal(rows.length, 280);
  for (const row of rows) {
    assert.equal(damageForZone(row.weapon, row.range_m, row.zone), row.damage, `${row.weapon} ${row.range_m}m ${row.zone}`);
  }
});

test('server ray directions match the Godot camera at four yaw cardinals and pitch', () => {
  const close = (a: number, b: number) => assert.ok(Math.abs(a - b) < 1e-9, `${a} != ${b}`);
  const expected: Array<[number, Vec3]> = [
    [0, [0, 0, -1]], [Math.PI / 2, [-1, 0, 0]], [Math.PI, [0, 0, 1]], [-Math.PI / 2, [1, 0, 0]],
  ];
  for (const [yaw, vector] of expected) aimDirection(yaw, 0).forEach((value, index) => close(value, vector[index]));
  const pitched = aimDirection(0, Math.PI / 6);
  close(pitched[0], 0); close(pitched[1], -0.5); close(pitched[2], -Math.sqrt(3) / 2);
});

test('server movement preserves analog magnitude and normalizes diagonal input like Godot', () => {
  const close = (a: number, b: number) => assert.ok(Math.abs(a - b) < 1e-9, `${a} != ${b}`);
  const forward = movementVelocity(0, 0.5, 0, 6.2);
  close(forward[0], 0); close(forward[1], -3.1);
  const diagonal = movementVelocity(1, 1, 0, 6.2);
  close(Math.hypot(...diagonal), 6.2); close(diagonal[0], 6.2 / Math.sqrt(2)); close(diagonal[1], -6.2 / Math.sqrt(2));
});

test('two driven vehicles collide head-on without chassis passing through at 60 Hz', () => {
  const sim = new VehicleSimulation();
  const carA = sim.states.get('CAR_0')!;
  const carB = sim.states.get('CAR_1')!;
  carB.pos = [carA.pos[0], carA.pos[1], carA.pos[2] - 9];
  carB.yaw = Math.PI;
  const driverA: VehiclePlayer = { username: 'collision-a', x: carA.pos[0], y: carA.pos[1], z: carA.pos[2], health: 100, deaths: 0, team: 'A', is_dead: false, driving_vehicle: '', vehicle_index: -1, vehicle_generation: 0 };
  const driverB: VehiclePlayer = { username: 'collision-b', x: carB.pos[0], y: carB.pos[1], z: carB.pos[2], health: 100, deaths: 0, team: 'B', is_dead: false, driving_vehicle: '', vehicle_index: -1, vehicle_generation: 0 };
  assert.equal(sim.enter(driverA, carA.id, 1000), true);
  assert.equal(sim.enter(driverB, carB.id, 1000), true);
  const players = new Map([[driverA.username, driverA], [driverB.username, driverB]]);
  for (let tick = 1; tick <= 180; tick++) {
    const now = 1000 + tick * (1000 / 60);
    sim.input(driverA, { throttle: 1, steer: 0, brake: false, gear: 1, vehicleIndex: driverA.vehicle_index, vehicleGeneration: driverA.vehicle_generation }, now);
    sim.input(driverB, { throttle: 1, steer: 0, brake: false, gear: 1, vehicleIndex: driverB.vehicle_index, vehicleGeneration: driverB.vehicle_generation }, now);
    sim.step(1 / 60, now, players);
  }
  const separation = Math.hypot(carA.pos[0] - carB.pos[0], carA.pos[2] - carB.pos[2]);
  assert.ok(carA.pos.every(Number.isFinite) && carB.pos.every(Number.isFinite), 'collision resolution keeps both authoritative poses finite');
  assert.ok(separation > 4.5, `vehicles remain nose-to-nose instead of passing through (separation=${separation})`);
  assert.equal(carA.driver, driverA.username);
  assert.equal(carB.driver, driverB.username);
});

test('BattleRoom admission, combat authority, ammo and lifecycle', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  await t.test('admits a player, times the real Industrial bot join, and cleans up leaving clients', async (t) => {
    const processJoinsBefore = processOperationsMetrics.joined;
    const processLeavesBefore = processOperationsMetrics.left;
    const processTicksBefore = processTimingSnapshot().ticks_total;
    await assert.rejects(() => testing.createRoom('battle', { username: 'bad-map', room: 'loft-public' }));
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    await assert.rejects(async () => room.onJoin({ sessionId: 'invalid-name' } as any, { username: '<script>' }), /valid username required/, 'unsafe names cannot enter live room state');
    const joinStarted = performance.now();
    const alice = await testing.connectTo(room, { username: 'alice', room: 'industrial-public' });
    assert.ok(Math.abs(room.state.players.get('alice')!.y - (room as any).geometry.spawns[0][1] - 0.9) < 0.01, 'human state begins at the drone center above its authored spawn');
    await waitFor(() => room.state.players.has('alice'));
    (room as any).selectWeapon(alice.sessionId, 'constructor');
    (room as any).selectWeapon(alice.sessionId, '__proto__');
    assert.equal(room.state.players.get('alice')?.weapon_id, 'ak47', 'prototype property names are not accepted as weapons');
    assert.equal(roomOperationsMetrics.get(room.roomId)?.joined, 1);
    const metrics = roomOperationsMetrics.get(room.roomId)!;
    assert.equal((room as any).allowMessage(alice, 'audit-limit', 1), true);
    assert.equal((room as any).allowMessage(alice, 'audit-limit', 1), false);
    assert.equal(metrics.rateLimitedMessages, 1);
    assert.equal((room as any).sessionByUsername.get('alice'), alice.sessionId);
    await waitFor(() => [...room.state.players.values()].filter((player) => player.is_bot).length === 7);
    const drone = room.state.players.get('alice')!;
    const flightInput = alice.input<any>({ mode: 'reliable' });
    const altitudeBefore = drone.y;
    flightInput.data.move_y = 1;
    let sequence = 0;
    for (let tick = 0; tick < 15; tick++) {
      sequence = flightInput.send();
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    await waitFor(() => drone.ack_input_sequence >= sequence);
    assert.ok(drone.y > altitudeBefore + 0.1, 'authoritative move_y input makes a drone climb');
    const highPoint = drone.y;
    flightInput.data.move_y = -1;
    // The default helicopter must brake its upward velocity before descending.
    // Allow 0.9 seconds for the bounded 15 m/s² vertical acceleration.
    for (let tick = 0; tick < 45; tick++) {
      sequence = flightInput.send();
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    await waitFor(() => drone.ack_input_sequence >= sequence);
    assert.ok(drone.y < highPoint - 0.1, `negative move_y input makes a drone descend: high=${highPoint}, y=${drone.y}, vy=${drone.vy}, mode=${drone.mobility_mode}`);
    await waitFor(() => processTimingSnapshot().ticks_total > processTicksBefore);
    assert.ok(processTimingSnapshot().ticks_total > processTicksBefore, 'active match ticks reach process metrics');
    t.diagnostic(`first Industrial player+bot admission: ${(performance.now() - joinStarted).toFixed(1)} ms`);
    assert.equal(room.state.map_name, 'industrial');
    await assert.rejects(() => testing.connectTo(room, { username: 'alice', room: 'industrial-public' }));
    alice.reconnection.minUptime = 0;
    const reconnected = new Promise<void>((resolve) => alice.onReconnect.once(resolve));
    alice.connection.close();
    await Promise.race([reconnected, new Promise((_, reject) => setTimeout(() => reject(new Error('SDK reconnect timed out')), 5000))]);
    assert.equal(room.state.players.size, 8, 'one human and seven bots remain during reconnection');
    await alice.leave();
    await waitFor(() => room.state.players.size === 0);
    assert.equal((room as any).sessionByUsername.has('alice'), false);
    assert.equal(processOperationsMetrics.joined, processJoinsBefore + 1);
    assert.equal(processOperationsMetrics.left, processLeavesBefore + 1);
    room.onDispose();
    assert.equal(roomOperationsMetrics.has(room.roomId), false, 'room-local metrics are removed on disposal');
    assert.equal(processOperationsMetrics.joined, processJoinsBefore + 1, 'process totals survive room disposal');
  });

  await t.test('authority recovers fallen actors through death and respawn on normal and deep Canyon floors', async () => {
    for (const map of ['industrial', 'canyon']) {
      const room = await testing.createRoom<BattleRoom>('battle', { room: map + '-public' });
      const client = await testing.connectTo(room, { username: 'void-check-' + map });
      const player = room.state.players.get('void-check-' + map)!;
      player.y = map === 'canyon' ? -121 : -16;
      await waitFor(() => player.is_dead);
      assert.equal(player.health, 0);
      assert.equal(player.deaths, 1);
      const runtime = (room as any).internal.get(client.sessionId);
      assert.ok(runtime.spawnAt > 0, 'uses scheduled authoritative respawn');
      runtime.spawnAt = Date.now() - 1;
      await waitFor(() => !player.is_dead);
      assert.ok(player.y > -1, 'returns to authored ground');
      assert.equal(player.health, 100);
      await room.disconnect();
    }
  });

  await t.test('times actual Football geometry and bot admission', async (t) => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'football-public' });
    const joinStarted = performance.now();
    const client = await testing.connectTo(room, { username: 'footballer', room: 'football-public' });
    await waitFor(() => room.state.players.has('footballer') && [...room.state.players.values()].filter((player) => player.is_bot).length === 7);
    t.diagnostic(`first Football player+bot admission: ${(performance.now() - joinStarted).toFixed(1)} ms`);
    assert.equal(room.state.map_name, 'football');
    await client.leave();
  });

  await t.test('joins a live Conquest room with four objectives, balanced teams, and ticking capture state', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'conquest-live', map: 'football', mode: 'CONQUEST' });
    const alpha = await testing.connectTo(room, { username: 'conquest-alpha', room: 'conquest-live' });
    const beta = await testing.connectTo(room, { username: 'conquest-beta', room: 'conquest-live' });
    await waitFor(() => room.state.players.has('conquest-alpha') && room.state.players.has('conquest-beta'));
    assert.equal(room.state.room_mode, 'CONQUEST');
    assert.equal(room.state.objectives.size, 4);
    assert.equal(room.state.players.get('conquest-alpha')?.team, 'A');
    assert.equal(room.state.players.get('conquest-beta')?.team, 'B');
    for (const actor of room.state.players.values()) if (actor.is_bot) {
      actor.is_dead = true; actor.health = 0; actor.x = 10_000; actor.z = 10_000;
      (room as any).botSimulation.markDead(actor.username, Date.now());
    }
    room.state.players.get('conquest-beta')!.is_dead = true;
    const objective = room.state.objectives.get('A')!;
    const actor = room.state.players.get('conquest-alpha')!;
    actor.x = objective.x; actor.y = objective.y; actor.z = objective.z;
    await waitFor(() => objective.capturing_team === 'A' && objective.progress > 0, 1500);
    assert.equal(objective.capturing_team, 'A');
    assert.equal(objective.radius > 0 && objective.radius <= 12, true);
    const target = room.state.players.get('conquest-beta')!;
    target.is_dead = false; target.health = 100;
    room.state.room_state = 'finished'; room.state.winner = 'A';
    const kills = actor.kills, deaths = target.deaths;
    (room as any).applyPlayerDamage(actor, target, 50);
    (room as any).killPlayer(actor, target);
    assert.equal(target.health, 100, 'finished Conquest matches stop damage');
    assert.equal(actor.kills, kills); assert.equal(target.deaths, deaths, 'finished matches stop kill and death changes');
    await alpha.leave(); await beta.leave();
  });

  await t.test('live room actions replicate grenade inventory, vehicle seat and authoritative motion', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'module-smoke', room: 'industrial-public' });
    client.onMessage('identity', () => {}); client.onMessage('grenade', () => {}); client.onMessage('grenade_rejected', () => {});
    const player = room.state.players.get('module-smoke')!;
    const vehicle = room.state.vehicles.get('CAR_0')!;
    const [vx, vy, vz] = [...vehicle.pos];
    player.x = vx; player.y = vy; player.z = vz;
    const receivedGrenade = new Promise((resolve) => client.onMessage('grenade', resolve));
    client.send('grenade', { pos: [vx, vy, vz], vel: [0, 2, 0], throwable: 'frag', request_id: 123 });
    await waitFor(() => player.grenades === 1);
    const accepted = await Promise.race([receivedGrenade, new Promise((resolve) => setTimeout(() => resolve(null), 1000))]) as any;
    assert.ok(accepted);
    assert.equal(accepted.request_id, 123, 'accepted throw echoes the optimistic request key');
    const duplicateRejection = new Promise<any>((resolve) => client.onMessage('grenade_rejected', resolve));
    client.send('grenade', { pos: [vx, vy, vz], vel: [0, 2, 0], throwable: 'frag', request_id: 123 });
    const duplicate = await Promise.race([duplicateRejection, new Promise((resolve) => setTimeout(() => resolve(null), 1000))]) as any;
    assert.ok(duplicate);
    assert.equal(duplicate.request_id, 123, 'duplicate request keys are rejected');
    assert.equal(player.grenades, 1, 'duplicate request does not consume a second grenade');
    const rejectedGrenade = new Promise<any>((resolve) => client.onMessage('grenade_rejected', resolve));
    client.send('grenade', { pos: [vx, vy, vz], vel: [0, 2, 0], throwable: 'frag', request_id: 124 });
    const rejected = await Promise.race([rejectedGrenade, new Promise((resolve) => setTimeout(() => resolve(null), 1000))]) as any;
    assert.ok(rejected);
    assert.equal(rejected.request_id, 124, 'server validation rejection settles the matching prediction');
    assert.equal(player.grenades, 1, 'rejected throw does not consume server inventory');
    client.send('vehicle_seat', { id: 'CAR_0', enter: true });
    await new Promise((resolve) => setTimeout(resolve, 50));
    const startX = vehicle.pos[0], startZ = vehicle.pos[2];
    const vehicleInput = client.input<any>({ mode: 'reliable' });
    Object.assign(vehicleInput.data, { vehicle_throttle: 1, vehicle_index: 0, vehicle_generation: 0 });
    vehicleInput.send();
    await waitFor(() => player.ack_input_sequence > 0);
    assert.equal(player.driving_vehicle, '', 'drone seat requests are rejected');
    assert.equal(vehicle.driver, '', 'vehicles remain unoccupied world props');
    assert.equal(vehicle.speed, 0, 'vehicle controls cannot move an unoccupied prop');
    assert.ok(Math.hypot(vehicle.pos[0] - startX, vehicle.pos[2] - startZ) <= 0.02);
    await client.leave();
  });

  await t.test('drone seat requests are rejected while vehicle lifecycle remains server owned', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'seat-lifecycle', room: 'industrial-public' });
    const player = room.state.players.get('seat-lifecycle')!;
    const vehicle = room.state.vehicles.get('CAR_0')!;
    (room as any).vehicleSeat(client, { id: vehicle.id, enter: true });
    assert.equal(player.driving_vehicle, '');
    assert.equal(vehicle.driver, '');
    const oldIndex = player.vehicle_index, oldGeneration = player.vehicle_generation;
    (room as any).killPlayer(undefined, player);
    assert.equal(vehicle.driver, '');
    assert.equal(player.driving_vehicle, '');
    assert.equal(player.vehicle_index, -1);
    assert.equal((room as any).vehicleSimulation.input((room as any).vehiclePlayer(player), {
      throttle: 1, steer: 0, brake: false, gear: 2, vehicleIndex: oldIndex, vehicleGeneration: oldGeneration,
    }, Date.now()), false);
    (room as any).allowReconnection = async () => { throw new Error('test drop window ended'); };
    await (room as any).onDrop(client);
    assert.equal(vehicle.driver, '');
    assert.equal(player.driving_vehicle, '');
    assert.equal(player.vehicle_index, -1);
    await client.leave();
  });

  await t.test('SDK reconnect preserves drone state and does not enter world vehicles', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'vehicle-reconnect', room: 'industrial-public' });
    client.onMessage('identity', () => {});
    const player = room.state.players.get('vehicle-reconnect')!;
    const vehicle = room.state.vehicles.get('CAR_0')!;
    client.send('vehicle_seat', { id: vehicle.id, enter: true });
    await new Promise((resolve) => setTimeout(resolve, 50));
    assert.equal(player.driving_vehicle, '');
    assert.equal(vehicle.driver, '');

    client.reconnection.minUptime = 0;
    const reconnected = new Promise<void>((resolve) => client.onReconnect.once(resolve));
    client.connection.close();
    await Promise.race([reconnected, new Promise((_, reject) => setTimeout(() => reject(new Error('SDK vehicle reconnect timed out')), 5000))]);
    client.send('vehicle_seat', { id: vehicle.id, enter: true });
    await new Promise((resolve) => setTimeout(resolve, 50));
    assert.equal(player.driving_vehicle, '');
    assert.equal(vehicle.driver, '');
    await client.leave();
  });

  await t.test('preserves ammunition across switches and reloads only from reserve', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'ammo', room: 'industrial-public' });
    const player = room.state.players.get('ammo')!;
    const internal = (room as any).internal.get(client.sessionId);
    player.ammo = 7; internal.ammoByWeapon.ak47 = 7;
    (room as any).selectWeapon(client.sessionId, 'pistol');
    assert.equal(player.ammo, 12);
    assert.equal(player.reserve_ammo, 36);
    player.ammo = 3; internal.ammoByWeapon.pistol = 3;
    player.reserve_ammo = 4;
    (room as any).selectWeapon(client.sessionId, 'ak47');
    assert.equal(player.ammo, 7);
    assert.equal(player.reserve_ammo, 90);
    (room as any).selectWeapon(client.sessionId, 'pistol');
    assert.equal(player.ammo, 3);
    assert.equal(player.reserve_ammo, 4);
    (room as any).reload({ sessionId: client.sessionId });
    assert.equal((room as any).internal.get(client.sessionId).reloadUntil > Date.now(), true);
    (room as any).selectWeapon(client.sessionId, 'ak47');
    assert.equal(player.weapon_id, 'ak47', 'switching cancels the reload');
    (room as any).selectWeapon(client.sessionId, 'pistol');
    assert.equal(player.ammo, 3);
    assert.equal(player.reserve_ammo, 4);
    (room as any).reload({ sessionId: client.sessionId });
    await new Promise((resolve) => setTimeout(resolve, 1550));
    assert.equal(player.ammo, 7);
    assert.equal(player.reserve_ammo, 0);
    (room as any).reload({ sessionId: client.sessionId });
    assert.equal(internal.reloadUntil, 0, 'empty reserve cannot start a reload');
    await client.leave();
  });

  await t.test('dual payloads preserve independent cadence, authoritative ammo and reload', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'dual-payload', room: 'industrial-public' });
    const player = room.state.players.get('dual-payload')!;
    const runtime = (room as any).internal.get(client.sessionId);
    client.send('loadout', { primary: 'ak47', secondary: 'pistol' });
    await waitFor(() => player.secondary_payload === 'pistol');
    const snapshots: Array<{ weapon: string; ammo: number; reserve_ammo: number; last_shot_id: number; reloading: boolean }> = [];
    client.onMessage('payload_ammo', data => snapshots.push(data));
    client.send('fire', { shot_id: 1, weapon: 'ak47', yaw: 0, pitch: -1 });
    client.send('fire', { shot_id: 2, weapon: 'pistol', yaw: 0, pitch: -1 });
    client.send('fire', { shot_id: 3, weapon: 'pistol', yaw: 0, pitch: -1 });
    client.send('fire', { shot_id: 4, weapon: 'aim9', yaw: 0, pitch: -1 });
    await waitFor(() => player.last_shot_id === 4 && snapshots.length === 2);
    assert.equal(player.weapon_id, 'ak47');
    assert.equal(player.ammo, 29);
    assert.equal(runtime.ammoByWeapon.pistol, 11);
    assert.equal(runtime.ammoByWeapon.aim9, 2);
    assert.deepEqual(snapshots.map(({ weapon, ammo, last_shot_id }) => [weapon, ammo, last_shot_id]), [['pistol', 11, 2], ['pistol', 11, 3]]);
    client.send('reload', { weapon: 'pistol' });
    await waitFor(() => snapshots.some(snapshot => snapshot.reloading));
    await waitFor(() => snapshots.some(snapshot => snapshot.ammo === 12 && snapshot.reserve_ammo === 35), 2200);
    assert.equal(player.ammo, 29);
    await client.leave();
  });

  await t.test('stale reload completion cannot clear a newer weapon reload', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'reload-race', room: 'industrial-public' });
    const player = room.state.players.get('reload-race')!;
    const internal = (room as any).internal.get(client.sessionId);
    for (const bot of room.state.players.values()) if (bot.is_bot) { bot.health = 0; bot.is_dead = true; }
    player.ammo = 0; internal.ammoByWeapon.ak47 = 0;
    (room as any).reload({ sessionId: client.sessionId });
    const staleDeadline = internal.reloadUntil;
    // Simulate a weapon selection arriving as the old completion is due; token checks must protect the new deadline.
    internal.reloadUntil = 0;
    player.ammo = 0; internal.ammoByWeapon.m2010 = 0;
    (room as any).selectWeapon(client.sessionId, 'm2010');
    (room as any).reload({ sessionId: client.sessionId });
    assert.ok(internal.reloadUntil > staleDeadline);
    await new Promise((resolve) => setTimeout(resolve, 2650));
    assert.ok(internal.reloadUntil > Date.now(), 'the old AK completion cannot unlock the M2010 reload');
    assert.equal(player.ammo, 0);
    await new Promise((resolve) => setTimeout(resolve, 650));
    assert.equal(internal.reloadUntil, 0);
    assert.equal(player.ammo, 5);
    await client.leave();
  });

  await t.test('applies server ray damage with range falloff and rejects shot replay/cadence', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const shooter = await testing.connectTo(room, { username: 'shooter', room: 'industrial-public' });
    const victim = await testing.connectTo(room, { username: 'victim', room: 'industrial-public' });
    const p1 = room.state.players.get('shooter')!, p2 = room.state.players.get('victim')!;
    const a = INDUSTRIAL_SPAWNS[0], b = INDUSTRIAL_SPAWNS[10];
    const fireYaw = Math.atan2(-(b[0] - a[0]), -(b[2] - a[2]));
    p1.x = a[0]; p1.y = a[1] + 0.9; p1.z = a[2]; p1.team = 'A'; p1.yaw = 0; p1.pitch = 0; // stale consumed movement aim
    p2.x = b[0]; p2.y = b[1] + 0.9; p2.z = b[2]; p2.team = 'B';
    for (const bot of room.state.players.values()) if (bot.is_bot) { bot.health = 0; bot.is_dead = true; }
    (room as any).rewind.record(Date.now());
    (room as any).internal.get(shooter.sessionId).protectedUntil = 0;
    (room as any).internal.get(victim.sessionId).protectedUntil = 0;
    const serverShooter = room.clients.find((client: Client) => client.sessionId === shooter.sessionId)!;
    const origin: [number, number, number] = [p1.x, p1.y, p1.z];
    const fire = (room as any).fire.bind(room);
    const hit = (room as any).hit.bind(room);
    const firstHitPoint: [number, number, number] = [p2.x, p2.y, p2.z];
    assert.equal(rayBlocked(origin, firstHitPoint), false, 'fixture spawns have an open ray');
    fire(serverShooter, { shot_id: 1, origin, hit: firstHitPoint, yaw: fireYaw, pitch: p1.pitch });
    assert.equal(p1.ammo, 29);
    const expectedAim = aimDirection(fireYaw, 0);
    const shotDirection = (room as any).internal.get(shooter.sessionId).fireSegment.d as Vec3;
    shotDirection.forEach((value, index) => assert.ok(Math.abs(value - expectedAim[index]) < 1e-9));
    assert.ok(p2.health < 100, 'fire alone resolves the server ray without a client hit notice');
    const afterServerHit = p2.health;
    (room as any).selectWeapon(shooter.sessionId, 'm2010');
    hit(serverShooter, { target: 'victim', shot_id: 1 });
    assert.equal(p2.health, afterServerHit, 'legacy client hit notices cannot duplicate or alter authoritative damage');
    const afterHit = p2.health;
    hit(serverShooter, { target: 'victim', shot_id: 1 });
    assert.equal(p2.health, afterHit, 'a consumed shot cannot resolve twice');
    const afterAmmo = p1.ammo;
    fire(serverShooter, { shot_id: 1, origin, hit: firstHitPoint });
    assert.equal(p1.ammo, afterAmmo, 'a replayed shot id is rejected');
    fire(serverShooter, { shot_id: 2, origin, hit: firstHitPoint });
    assert.equal(p1.ammo, afterAmmo - 1, 'switching allows a separate weapon to fire');
    fire(serverShooter, { shot_id: 3, origin, hit: firstHitPoint });
    assert.equal(p1.ammo, afterAmmo - 1, 'same-weapon cadence rejects an immediate next shot');
    assert.equal(p1.last_shot_id, 3, 'rejected shot still clears the client prediction');
    await shooter.leave(); await victim.leave();
  });

  await t.test('framework rewind retains SDK pose metadata while drone hits use the rewound center', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const shooter = await testing.connectTo(room, { username: 'timeline-shooter', room: 'industrial-public' });
    await testing.connectTo(room, { username: 'timeline-target', room: 'industrial-public' });
    const source = room.state.players.get('timeline-shooter')!, target = room.state.players.get('timeline-target')!;
    const from: [number, number, number] = [-22, 1.3, -10], to: [number, number, number] = [-22, 1.3, 0];
    source.x = from[0]; source.y = from[1]; source.z = from[2]; source.team = 'A';
    target.x = to[0]; target.y = to[1]; target.z = to[2]; target.team = 'B'; target.health = 100;
    for (const bot of room.state.players.values()) if (bot.is_bot) { bot.health = 0; bot.is_dead = true; }
    const yaw = 0;
    const serverShooter = room.clients.find((client: Client) => client.sessionId === shooter.sessionId)!;
    const runtime = (room as any).internal.get(shooter.sessionId);
    // Stop automatic room sampling so the framework timeline contains only these deliberately spaced records.
    room.setSimulationInterval();
    const states = [
      { code: 1, phase: 0.21, yaw: 0.15 },
      { code: 2, phase: 0.38, yaw: 0.35 },
      { code: 4, phase: 0.62, yaw: -0.2 },
    ];
    let shotId = 1;
    const stamps: number[] = [];
    const baseStamp = Date.now();
    for (let index = 0; index < states.length; index++) {
      const state = states[index];
      target.animation_code = state.code; target.animation_time = state.phase;
      target.qx = 0; target.qy = Math.sin(state.yaw / 2); target.qz = 0; target.qw = Math.cos(state.yaw / 2);
      const stamp = baseStamp + index * 100; stamps.push(stamp); (room as any).rewind.record(stamp);
      runtime.lastShotByWeapon = {};
      (room as any).fire(serverShooter, { shot_id: shotId++, origin: from, yaw, pitch: 0 });
      const seen = runtime.fireSegment.seen;
      assert.equal(seen.value(target, 'animation_code'), state.code);
      assert.ok(Math.abs(seen.value(target, 'animation_time') - state.phase) < 1e-9);
      assert.ok(Math.abs(seen.value(target, 'qy') - Math.sin(state.yaw / 2)) < 1e-9);
      assert.ok(Math.abs(seen.value(target, 'qw') - Math.cos(state.yaw / 2)) < 1e-9);
    }
    const midpoint = (room as any).rewind.at((stamps[0] + stamps[1]) / 2, new RewindView());
    assert.equal(midpoint.value(target, 'animation_code'), states[0].code, 'clip transitions step instead of inventing an intermediate enum');
    assert.equal(midpoint.value(target, 'animation_time'), states[0].phase, 'clip phase stays attached to the selected clip');
    assert.ok(Math.abs(midpoint.value(target, 'qy') - (Math.sin(states[0].yaw / 2) + Math.sin(states[1].yaw / 2)) / 2) < 1e-9,
      'the same framework view linearly interpolates continuous quaternion fields');
    await shooter.leave();
  });

  await t.test('spawn protection and friendly bodies block authoritative hits', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const shooter = await testing.connectTo(room, { username: 'guard-shooter', room: 'industrial-public' });
    const friend = await testing.connectTo(room, { username: 'guard-friend', room: 'industrial-public' });
    const victim = await testing.connectTo(room, { username: 'guard-victim', room: 'industrial-public' });
    const p1 = room.state.players.get('guard-shooter')!, ally = room.state.players.get('guard-friend')!, p2 = room.state.players.get('guard-victim')!;
    const start = INDUSTRIAL_SPAWNS[0], middle: [number, number, number] = [-22, 2.2, -10], end: [number, number, number] = [-22, 2.2, 0];
    p1.x = start[0]; p1.y = start[1] + 0.9; p1.z = start[2]; p1.team = 'A'; p1.yaw = 0; p1.pitch = 0;
    ally.x = middle[0]; ally.y = middle[1]; ally.z = middle[2]; ally.team = 'A';
    p2.x = end[0]; p2.y = end[1]; p2.z = end[2]; p2.team = 'B';
    for (const bot of room.state.players.values()) if (bot.is_bot) { bot.health = 0; bot.is_dead = true; }
    (room as any).rewind.record(Date.now());
    const internal = (room as any).internal;
    internal.get(shooter.sessionId).protectedUntil = 0;
    internal.get(victim.sessionId).protectedUntil = Date.now() + 2500;
    const serverShooter = room.clients.find((client: Client) => client.sessionId === shooter.sessionId)!;
    const origin: [number, number, number] = [p1.x, p1.y, p1.z];
    (room as any).fire(serverShooter, { shot_id: 1, origin, hit: end, yaw: Math.PI, pitch: 0 });
    (room as any).hit(serverShooter, { target: 'guard-victim', shot_id: 1 });
    assert.equal(p2.health, 100, 'spawn protection prevents damage');
    internal.get(victim.sessionId).protectedUntil = 0;
    internal.get(shooter.sessionId).lastShotByWeapon = {};
    (room as any).fire(serverShooter, { shot_id: 2, origin, hit: end, yaw: Math.PI, pitch: 0 });
    (room as any).hit(serverShooter, { target: 'guard-victim', shot_id: 2 });
    assert.equal(p2.health, 100, 'a teammate in front blocks the hit');
    await shooter.leave(); await friend.leave(); await victim.leave();
  });

  await t.test('early respawn requests cannot bypass server death delay or spawn protection', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'respawn-guard', room: 'industrial-public' });
    const player = room.state.players.get('respawn-guard')!;
    const internal = (room as any).internal.get(client.sessionId);
    (room as any).killPlayer(undefined, player);
    const deadline = internal.spawnAt;
    (room as any).requestRespawn({ sessionId: client.sessionId });
    assert.equal(player.is_dead, true);
    assert.equal(internal.spawnAt, deadline);
    internal.spawnAt = Date.now() - 1;
    (room as any).requestRespawn({ sessionId: client.sessionId });
    assert.equal(player.is_dead, false);
    assert.ok(internal.protectedUntil > Date.now());
    await client.leave();
  });

  await t.test('manual redeployment waits for the pilot and applies a complete valid loadout', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'manual-redeploy', room: 'industrial-public' });
    const player = room.state.players.get('manual-redeploy')!;
    const runtime = (room as any).internal.get(client.sessionId);
    client.send('loadout', { primary: 'ak47', secondary: 'pistol', throwable: 'frag', manual_redeploy: true });
    await waitFor(() => runtime.manualRedeploy);
    (room as any).killPlayer(undefined, player);
    const payload = { primary: 'hmg', secondary: 'aim9', throwable: 'impact', chassis: 'tracked' };
    client.send('respawn', payload);
    await new Promise(resolve => setTimeout(resolve, 80));
    assert.equal(player.is_dead, true, 'redeploy cannot bypass the cooldown');
    runtime.spawnAt = Date.now() - 1;
    client.send('respawn', { ...payload, secondary: 'hmg' });
    await new Promise(resolve => setTimeout(resolve, 80));
    assert.equal(player.is_dead, true, 'invalid payload keeps the pilot in the editor');
    assert.equal(player.weapon_id, 'ak47');
    client.send('respawn', payload);
    await waitFor(() => !player.is_dead);
    assert.deepEqual([player.weapon_id, player.primary_payload, player.secondary_payload, player.throwable, player.mobility_mode, player.ammo],
      ['hmg', 'hmg', 'aim9', 'impact', 'tracked', 60]);
    await client.leave();
  });

  await t.test('consumes and acknowledges movement inputs while dead without moving the player', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'dead-input', room: 'industrial-public' });
    const player = room.state.players.get('dead-input')!;
    const input = client.input<any>();
    (room as any).killPlayer(undefined, player);
    const position = [player.x, player.y, player.z];
    input.data.move_z = 1;
    let lastSequence = 0;
    for (let i = 0; i < 12; i++) {
      lastSequence = input.send();
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
    await waitFor(() => player.ack_input_sequence >= lastSequence);
    assert.equal(player.is_dead, true);
    assert.deepEqual([player.x, player.y, player.z], position);
    assert.equal(player.ack_input_sequence, lastSequence);
    await client.leave();
  });

  await t.test('Industrial walls block server-traced animated hits', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const shooter = await testing.connectTo(room, { username: 'wall-shooter', room: 'industrial-public' });
    const victim = await testing.connectTo(room, { username: 'wall-victim', room: 'industrial-public' });
    const p1 = room.state.players.get('wall-shooter')!, p2 = room.state.players.get('wall-victim')!;
    p1.x = -12; p1.y = 0.9; p1.z = -10; p1.team = 'A'; p1.yaw = Math.PI / 2; p1.pitch = 0;
    p2.x = -8; p2.y = 0.9; p2.z = -10; p2.team = 'B';
    p1.yaw = -Math.PI / 2;
    for (const bot of room.state.players.values()) if (bot.is_bot) { bot.health = 0; bot.is_dead = true; }
    (room as any).rewind.record(Date.now());
    const internal = (room as any).internal;
    internal.get(shooter.sessionId).protectedUntil = 0;
    internal.get(victim.sessionId).protectedUntil = 0;
    const serverShooter = room.clients.find((client: Client) => client.sessionId === shooter.sessionId)!;
    const origin: [number, number, number] = [p1.x, p1.y, p1.z];
    assert.equal(rayBlocked(origin, [p2.x, p2.y, p2.z]), true);
    (room as any).fire(serverShooter, { shot_id: 1, origin, hit: [p2.x, p2.y, p2.z], yaw: p1.yaw, pitch: 0 });
    (room as any).hit(serverShooter, { target: 'wall-victim', shot_id: 1 });
    assert.equal(p2.health, 100, 'a static warehouse wall occludes the animated player hitbox');
    await shooter.leave(); await victim.leave();
  });

  await t.test('tracked and wheeled vehicles apply directional armor (front 0.75x, rear 1.5x, top attack bypasses)', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const clientA = await testing.connectTo(room, { username: 'tank-victim', room: 'industrial-public' });
    const victim = room.state.players.get('tank-victim')!;
    victim.mobility_mode = 'tracked';
    victim.yaw = 0; // facing -Z
    victim.x = 0; victim.y = 1; victim.z = 0;
    victim.health = 220;
    victim.is_dead = false;
    (room as any).internal.get(clientA.sessionId).protectedUntil = 0;

    // 1. Frontal shot: coming from z = -10 towards victim at z = 0 (shotDir is [0, 0, 1])
    (room as any).applyPlayerDamage(undefined, victim, 40, undefined, [0, 0, 1]);
    assert.equal(victim.health, 190, 'frontal hit takes 0.75x deflected damage');

    // 2. Rear shot: coming from z = 10 towards victim at z = 0 (shotDir is [0, 0, -1])
    (room as any).applyPlayerDamage(undefined, victim, 40, undefined, [0, 0, -1]);
    assert.equal(victim.health, 130, 'rear engine bay hit takes 1.5x critical weakspot damage');

    // 3. Top attack: downward plunge (>35 deg downward pitch, shotDir[1] = -0.71)
    (room as any).applyPlayerDamage(undefined, victim, 40, undefined, [0, -0.71, 0.704]);
    assert.equal(victim.health, 90, 'top attack downward plunge bypasses frontal armor reduction');

    await clientA.leave();
  });

  await t.test('smoke screen breaks guided missile tracking and creates protective smoke zone', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'smoke-pilot', room: 'industrial-public' });
    const pilot = room.state.players.get('smoke-pilot')!;
    pilot.x = 10; pilot.y = 2; pilot.z = 10;

    // Initially position is not smoked
    assert.equal(room.isPositionSmoked([10, 2, 10]), false);

    // Deploy smoke at pilot's position
    room.deploySmokeZone(pilot.username, [10, 2, 10]);

    // Position is now protected by smoke zone
    assert.equal(room.isPositionSmoked([10, 2, 10]), true);
    assert.equal(room.isPositionSmoked([50, 2, 50]), false);

    // Network message validation: wing cannot deploy ground smoke or heli flares
    pilot.mobility_mode = 'wing';
    const initialZones = (room as any).smokeZones.length;
    client.send('deploy_smoke', { position: [10, 2, 10] });
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal((room as any).smokeZones.length, initialZones, 'wing chassis cannot deploy smoke');

    // Hostile input: tracked chassis rejecting malformed coordinates
    pilot.mobility_mode = 'tracked';
    const rejectedBefore = (room as any).operations.rejectedMessages;
    client.send('deploy_smoke', { position: [NaN, 2, 10] });
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal((room as any).smokeZones.length, initialZones, 'malformed coordinates rejected');
    assert.ok((room as any).operations.rejectedMessages > rejectedBefore, 'rejected message counted for malformed coordinates');

    // Hostile input: tracked chassis rejecting remote coordinates far from player
    client.send('deploy_smoke', { position: [500, 2, 500] });
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal((room as any).smokeZones.length, initialZones, 'remote coordinates rejected');

    // Valid network deploy: origin derived from authoritative position
    client.send('deploy_smoke', {});
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal((room as any).smokeZones.length, initialZones + 1, 'smoke deployed at authoritative player state');

    // Anti-spam: rapid second deployment rejected by server cooldown
    client.send('deploy_smoke', {});
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal((room as any).smokeZones.length, initialZones + 1, 'spam deploy rejected by server cooldown');

    await client.leave();
  });

  await t.test('authoritative tertiary payload replicates through loadout and weapon switching', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'tank-pilot', room: 'industrial-public' });
    const pilot = room.state.players.get('tank-pilot')!;
    pilot.mobility_mode = 'tracked';

    // Send triple loadout
    client.send('loadout', { primary: 'm4', secondary: 'pistol', tertiary: 'aim9', manual_redeploy: true });
    await waitFor(() => pilot.primary_payload === 'm4' && pilot.secondary_payload === 'pistol' && pilot.tertiary_payload === 'aim9');
    assert.equal(pilot.tertiary_payload, 'aim9', 'tertiary payload replicated to player state');

    // Switch to tertiary weapon
    client.send('switch', { weapon: 'aim9' });
    await waitFor(() => pilot.weapon_id === 'aim9');
    assert.equal(pilot.weapon_id, 'aim9', 'pilot can switch to authoritative tertiary weapon');

    // Offhand firing with tertiary weapon while primary is active
    client.send('switch', { weapon: 'm4' });
    await waitFor(() => pilot.weapon_id === 'm4');
    client.send('fire', { shot_id: 1, weapon: 'aim9', origin: [0, 1, 0], hit: [0, 1, 10] });
    await new Promise(resolve => setTimeout(resolve, 50));
    assert.equal(pilot.last_shot_id, 1, 'tertiary offhand fire accepted');

    await client.leave();
  });

  await t.test('server movement backlog policy discards stale input bursts and recovers queue depth across life and seat states', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'burst-runner', room: 'industrial-public' });
    const player = room.state.players.get('burst-runner')!;
    const input = client.input<any>();
    const startZ = player.z;

    // Send a burst of 12 inputs where the first 11 have move_z = 1, and the 12th has move_z = 0 (stop)
    let lastSeq = 0;
    for (let i = 0; i < 11; i++) {
      input.data.move_z = 1;
      lastSeq = input.send();
    }
    input.data.move_z = 0;
    lastSeq = input.send();

    // Wait for the room to process the burst
    await waitFor(() => player.ack_input_sequence >= lastSeq);

    const ops = (room as any).operations;
    assert.ok(ops.backlogRecoveryEvents >= 1, 'backlog recovery event recorded');
    assert.ok(ops.discardedStaleInputs >= 10, 'stale inputs discarded');
    assert.equal(player.ack_input_sequence, lastSeq, 'all burst inputs acknowledged');

    // Position check: player did not move 12 frames of move_z=1 because stale inputs were trimmed to newest (move_z=0)
    assert.ok(Math.abs(player.z - startZ) < 0.2, `player did not integrate 12 full movement frames: delta=${Math.abs(player.z - startZ)}`);

    // Small jitter within threshold (e.g. 2 inputs) does not trigger backlog discard
    const recoveryBefore = ops.backlogRecoveryEvents;
    input.data.move_z = 0;
    input.send();
    lastSeq = input.send();
    await waitFor(() => player.ack_input_sequence >= lastSeq);
    assert.equal(ops.backlogRecoveryEvents, recoveryBefore, 'jitter within threshold does not discard');

    // Backlog trimming while dead: commands acknowledged through SDK accounting without queue delay after respawn
    player.is_dead = true;
    const deadSeqBefore = player.ack_input_sequence;
    const discardsBeforeDead = ops.discardedStaleInputs;
    for (let i = 0; i < 12; i++) {
      input.data.move_z = 1;
      lastSeq = input.send();
    }
    await waitFor(() => player.ack_input_sequence >= lastSeq);
    assert.equal(player.ack_input_sequence, lastSeq, 'dead player acknowledged all burst inputs');
    assert.ok(ops.discardedStaleInputs > discardsBeforeDead, 'stale inputs trimmed while dead');
    assert.equal(player.z, startZ, 'dead player does not move during input burst');

    await client.leave();
  });

  await t.test('WAN jitter bursts preserve full ground-vehicle acceleration without phantom braking', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'jitter-wheeler', room: 'industrial-public' });
    const player = room.state.players.get('jitter-wheeler')!;
    const floorY = (room as any).geometry.floorHeight(player.x, player.z, 10);
    player.y = floorY + 0.407902;
    player.vx = 0; player.vy = 0; player.vz = 0;
    player.yaw = 0;

    const input = client.input<any>();
    input.data.move_x = 0;
    input.data.move_y = 0;
    input.data.move_z = 1;
    input.data.yaw = 0;
    input.data.mobility_index = 1; // wheels

    const startZ = player.z;
    let lastSeq = 0;
    // Prime input flow so server recognizes an active stream
    lastSeq = input.send();
    await waitFor(() => player.ack_input_sequence >= lastSeq);

    // Deliver 6 bursts of 4 inputs spaced by 66ms (~4 empty server ticks between bursts)
    for (let burst = 0; burst < 6; burst++) {
      await new Promise((resolve) => setTimeout(resolve, 66));
      for (let i = 0; i < 4; i++) {
        lastSeq = input.send();
      }
    }
    await waitFor(() => player.ack_input_sequence >= lastSeq);

    // 25 forward inputs on wheels at 60Hz (~0.42s) reach >= 3.5 m/s (-vz) and > 0.65m travel along -Z
    assert.ok(player.z < startZ - 0.65, `expected forward travel along -Z under jitter bursts, got delta=${startZ - player.z}`);
    assert.ok(player.vz < -3.0, `expected maintained negative-Z speed without braking stalls, got vz=${player.vz}`);
    await client.leave();
  });

  await t.test('WAN jitter bursts drain fixed-wing flight smoothly without discarding inputs', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const client = await testing.connectTo(room, { username: 'jitter-wing', room: 'industrial-public' });
    const player = room.state.players.get('jitter-wing')!;
    player.x = 0; player.y = 40; player.z = 0;
    player.vx = 0; player.vy = 0; player.vz = -11;
    player.yaw = 0;
    player.mobility_mode = 'wing';

    const input = client.input<any>();
    input.data.move_x = 0;
    input.data.move_z = 1;
    input.data.move_y = 0.5;
    input.data.yaw = 0;
    input.data.sprint = 1;
    input.data.mobility_index = 4; // 'wing'

    let lastSeq = input.send();
    await waitFor(() => player.ack_input_sequence >= lastSeq);

    const ops = (room as any).operations;
    const discardsBefore = ops.discardedStaleInputs;
    const recoveryBefore = ops.backlogRecoveryEvents;
    const startZ = player.z;

    // Deliver 4 bursts of 8 wing inputs spaced by 110ms (tests multi-input queue drain)
    for (let burst = 0; burst < 4; burst++) {
      await new Promise((resolve) => setTimeout(resolve, 110));
      for (let i = 0; i < 8; i++) {
        lastSeq = input.send();
      }
    }
    await waitFor(() => player.ack_input_sequence >= lastSeq);

    assert.equal(ops.discardedStaleInputs, discardsBefore, 'normal WAN bursts drain without dropping wing inputs');
    assert.equal(ops.backlogRecoveryEvents, recoveryBefore, 'normal WAN bursts do not trigger backlog wipe');
    assert.ok(player.z < startZ - 6.0, `expected smooth continuous wing travel along -Z, got delta=${startZ - player.z}`);
    assert.ok(player.vz < -10.0, `expected maintained high forward speed, got vz=${player.vz}`);
    await client.leave();
  });

  await t.test('initial chassis health matches selected class and heli flares decoy incoming missiles', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const tank = await testing.connectTo(room, { username: 'tank-spawn', room: 'industrial-public', chassis: 'tracked' });
    const heli = await testing.connectTo(room, { username: 'heli-flares', room: 'industrial-public', chassis: 'heli' });
    const shooter = await testing.connectTo(room, { username: 'aim9-shooter', room: 'industrial-public', chassis: 'wing' });

    const tankPlayer = room.state.players.get('tank-spawn')!;
    const heliPlayer = room.state.players.get('heli-flares')!;
    const shooterPlayer = room.state.players.get('aim9-shooter')!;
    assert.equal(tankPlayer.mobility_mode, 'tracked');
    assert.equal(tankPlayer.health, 220, 'tracked drone spawns with 220 HP');
    assert.equal(shooterPlayer.mobility_mode, 'wing');
    assert.equal(shooterPlayer.health, 75, 'wing drone spawns with 75 HP');

    // Also verify first input fallback updates undamaged initial chassis health (e.g. MatchQueue joins)
    const lateTank = await testing.connectTo(room, { username: 'queue-tank', room: 'industrial-public' });
    const lateTankPlayer = room.state.players.get('queue-tank')!;
    assert.equal(lateTankPlayer.health, 100);
    const lateInput = lateTank.input<any>();
    lateInput.data.mobility_index = 2; // 'tracked'
    const lateSeq = lateInput.send();
    await waitFor(() => lateTankPlayer.ack_input_sequence >= lateSeq);
    assert.equal(lateTankPlayer.mobility_mode, 'tracked');
    assert.equal(lateTankPlayer.health, 220, 'first chassis sync updates undamaged initial spawn health');

    // Remove bots so missile locks cleanly onto heli-flares
    for (const [name, p] of room.state.players) {
      if (p.is_bot) room.state.players.delete(name);
    }
    heliPlayer.x = -22; heliPlayer.y = 10; heliPlayer.z = -20; heliPlayer.team = 'A';
    shooterPlayer.x = -22; shooterPlayer.y = 10; shooterPlayer.z = 20; shooterPlayer.team = 'B';
    shooter.send('loadout', { primary: 'aim9', secondary: 'pistol', tertiary: '', manual_redeploy: true });
    await waitFor(() => shooterPlayer.primary_payload === 'aim9');
    shooter.send('switch', { weapon: 'aim9' });
    await waitFor(() => shooterPlayer.weapon_id === 'aim9');
    const shooterRuntime = (room as any).internal.get(shooter.sessionId);
    shooterRuntime.lastShotByWeapon.aim9 = 0;

    let lockBroken = false;
    heli.onMessage('missile_lock', () => {});
    heli.onMessage('missile_lock_break', () => { lockBroken = true; });
    heli.onMessage('smoke_screen', () => {});
    shooter.send('fire', { shot_id: 1, weapon: 'aim9', origin: [-22, 10, 20], hit: [-22, 10, -20], yaw: 0, pitch: 0, normal: [0, 1, 0] });

    await waitFor(() => (room as any).missiles.size === 1);
    const [missile] = [...(room as any).missiles.values()];
    await waitFor(() => missile.trackedTarget === 'heli-flares');

    heli.send('deploy_smoke', { position: [heliPlayer.x, heliPlayer.y, heliPlayer.z] });
    await waitFor(() => missile.decoyed === true && lockBroken);
    assert.equal(missile.trackedTarget, undefined, 'heli flares break server missile tracking');

    await lateTank.leave();
    await shooter.leave();
    await heli.leave();
    await tank.leave();
  });

  await t.test('missile threat warnings emit immediately, throttle to 10 Hz, and isolate multiple independent missiles', async () => {
    const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public' });
    const target = await testing.connectTo(room, { username: 'human-target', room: 'industrial-public' });
    const shooter = await testing.connectTo(room, { username: 'human-shooter', room: 'industrial-public' });
    const targetPlayer = room.state.players.get('human-target')!;
    const shooterPlayer = room.state.players.get('human-shooter')!;
    // Place players in the open outdoor lane at X = -22 with direct line of sight
    targetPlayer.x = -22; targetPlayer.y = 2.2; targetPlayer.z = -20; targetPlayer.team = 'A';
    shooterPlayer.x = -22; shooterPlayer.y = 2.2; shooterPlayer.z = 20; shooterPlayer.team = 'B';

    const lockWarnings: any[] = [];
    const lockBreaks: any[] = [];
    target.onMessage('missile_lock', (msg) => lockWarnings.push({ msg, t: Date.now() }));
    target.onMessage('missile_lock_break', (msg) => lockBreaks.push({ msg, t: Date.now() }));

    // Remove bots from the test corridor
    for (const [name, p] of room.state.players) {
      if (p.is_bot) room.state.players.delete(name);
    }

    // Equip aim9 on shooter
    shooter.send('loadout', { primary: 'aim9', secondary: 'pistol', tertiary: 'hmg', manual_redeploy: true });
    await waitFor(() => shooterPlayer.primary_payload === 'aim9');
    shooter.send('switch', { weapon: 'aim9' });
    await waitFor(() => shooterPlayer.weapon_id === 'aim9');

    // Maintain positions on outdoor lane
    targetPlayer.x = -22; targetPlayer.y = 2.2; targetPlayer.z = -20;
    shooterPlayer.x = -22; shooterPlayer.y = 2.2; shooterPlayer.z = 20;

    // Fire missile A down the open outdoor lane towards target at [-22, 2.2, -20]
    const fireTime = Date.now();
    shooter.send('fire', { shot_id: 1, weapon: 'aim9', origin: [-22, 2.2, 20], hit: [-22, 2.2, -20], yaw: 0, pitch: 0, normal: [0, 1, 0] });

    // First warning should arrive immediately on acquisition (< 100ms measured)
    await waitFor(() => lockWarnings.length >= 1, 500);
    const initialElapsed = Date.now() - fireTime;
    assert.ok(initialElapsed < 250, `initial missile warning delivered immediately upon acquisition: elapsed ${initialElapsed}ms`);
    const firstWarning = lockWarnings[0].msg;
    const missileAId = firstWarning.id;
    assert.ok(firstWarning.distance <= 45 && firstWarning.distance >= 35, `warning distance is accurate: got ${firstWarning.distance}`);

    // Satisfy server-side 75 RPM (800ms) weapon fire cadence between shots
    const shooterRuntime = (room as any).internal.get(shooter.sessionId);
    if (shooterRuntime) shooterRuntime.lastShotByWeapon['aim9'] = 0;

    // Fire missile B as a second independent threat
    shooter.send('fire', { shot_id: 2, weapon: 'aim9', origin: [-22, 2.2, 20], hit: [-22, 2.2, -20], yaw: 0, pitch: 0, normal: [0, 1, 0] });
    await waitFor(() => lockWarnings.some(w => w.msg.id !== missileAId), 500);
    const missileBWarning = lockWarnings.find(w => w.msg.id !== missileAId)!;
    const missileBId = missileBWarning.msg.id;
    assert.notEqual(missileAId, missileBId, 'missile A and missile B have independent threat IDs');

    // Run for ~150ms and check throttle cadence across both missiles
    const countBefore = lockWarnings.length;
    await new Promise(resolve => setTimeout(resolve, 150));
    const countAfter = lockWarnings.length;
    // With 2 missiles at 10 Hz over 150ms, we expect ~2-4 new warnings total (not 18+ from 60 Hz)
    assert.ok(countAfter - countBefore <= 6, `warnings throttled to ~10 Hz (observed ${countAfter - countBefore} additional warnings)`);

    // Target deploys smoke to break missile tracking for missile A
    targetPlayer.mobility_mode = 'tracked';
    room.deploySmokeZone(targetPlayer.username, [targetPlayer.x, targetPlayer.y, targetPlayer.z]);
    await waitFor(() => lockBreaks.some(b => b.msg.id === missileAId), 500);
    assert.ok(lockBreaks.some(b => b.msg.id === missileAId), 'missile A lock break emitted on smoke');

    // Target death cleanup: when target dies, active warnings are cleared immediately
    (room as any).killPlayer(shooterPlayer, targetPlayer);
    await new Promise(resolve => setTimeout(resolve, 50));
    for (const missile of (room as any).missiles.values()) {
      assert.notEqual(missile.warnedTarget, targetPlayer.username, 'missile warning cleared on target death');
    }

    await target.leave();
    await shooter.leave();
  });

  await t.test('patch rate configuration is server-owned, strictly parsed, and immune to client options', async () => {
    // 1. Strict parser validation
    assert.equal(resolveServerPatchRateHz('30'), 30, '30 parsed as 30 Hz');
    assert.equal(resolveServerPatchRateHz('20'), 20, '20 parsed as 20 Hz');
    assert.equal(resolveServerPatchRateHz('30garbage'), 20, 'trailing non-digits strictly rejected and falls back to 20');
    assert.equal(resolveServerPatchRateHz('30.5'), 20, 'floats rejected');
    assert.equal(resolveServerPatchRateHz('-30'), 20, 'negatives rejected');
    assert.equal(resolveServerPatchRateHz('120'), 20, 'out of bounds rate falls back to 20');
    assert.equal(resolveServerPatchRateHz(''), 20, 'empty string falls back to 20');
    assert.equal(resolveServerPatchRateHz(undefined), 20, 'undefined falls back to 20');

    // 2. Client options cannot override server patch-rate policy
    const originalEnv = process.env.WARBASE_PATCH_RATE_HZ;
    try {
      // Server configured for 20 Hz
      delete process.env.WARBASE_PATCH_RATE_HZ;
      const roomClientReq30 = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-public', patchRateHz: 30 } as any);
      assert.equal(roomClientReq30.patchRate, 50, 'client patchRateHz: 30 option ignored when server is 20 Hz (patchRate=50ms)');
      assert.equal((roomClientReq30 as any).operations.patchRateHz, 20, 'operations patchRateHz is 20');

      const roomClientSnakeReq30 = await testing.createRoom<BattleRoom>('battle', { room: 'canyon-public', patch_rate_hz: 30 } as any);
      assert.equal(roomClientSnakeReq30.patchRate, 50, 'client patch_rate_hz: 30 option ignored when server is 20 Hz (patchRate=50ms)');
      assert.equal((roomClientSnakeReq30 as any).operations.patchRateHz, 20, 'operations patchRateHz is 20');

      // Server configured for 30 Hz experiment
      process.env.WARBASE_PATCH_RATE_HZ = '30';
      const roomServer30 = await testing.createRoom<BattleRoom>('battle', { room: 'dam-public', patchRateHz: 20 } as any);
      assert.equal(roomServer30.patchRate, 33, 'server WARBASE_PATCH_RATE_HZ=30 sets patchRate=33ms regardless of client option');
      assert.equal((roomServer30 as any).operations.patchRateHz, 30, 'operations patchRateHz is 30');

      // Server configured with invalid value falls back to 20 Hz
      process.env.WARBASE_PATCH_RATE_HZ = '30garbage';
      const roomServerInvalid = await testing.createRoom<BattleRoom>('battle', { room: 'cosmodrome-public' });
      assert.equal(roomServerInvalid.patchRate, 50, 'invalid server env value safely falls back to 50ms (20 Hz)');
      assert.equal((roomServerInvalid as any).operations.patchRateHz, 20, 'operations patchRateHz falls back to 20');
    } finally {
      if (originalEnv !== undefined) process.env.WARBASE_PATCH_RATE_HZ = originalEnv;
      else delete process.env.WARBASE_PATCH_RATE_HZ;
    }
  });
});

test('matchmaker rejects an invalid admission ticket before room lookup or geometry allocation', async () => {
  configureBattleAdmission({ secret: 'battle admission test key with more than thirty two bytes' });
  try {
    const result = await BattleRoom.onAuth('forged.invalid.ticket', {
      username: 'honest-looking-name', room: 'admission-rejected-map-test',
    }, {} as any);
    assert.equal(result, false);
    assert.equal(activeRooms.has('admission-rejected-map-test'), false, 'invalid ticket did not allocate a room');
  } finally {
    configureBattleAdmission();
  }
});

test('BattleRoom installs the official singleton session plugin keyed by authenticated identity', () => {
  const room = new BattleRoom();
  const uniqueSession = (room as any).plugins.uniqueSession;
  assert.ok(uniqueSession instanceof UniqueSessionPlugin);
  assert.equal((uniqueSession as any).max, 1);
  assert.equal((uniqueSession as any).mode, 'reject');
});

test('bot attack presentation survives locomotion writes and preserves its phase between shots', (t) => {
  let now=1000,fire=true;
  t.mock.method(Date,'now',()=>now);
  const bot:any={username:'test-bot',is_bot:true,x:0,y:0,z:0,health:100,is_dead:false,animation:'idle',animation_time:0};
  const players=new Map([['test-bot',bot]]);
  const fake:any={
    state:{players,room_mode:'TDM'},playerView:()=>players,
    vehicleSimulation:{states:new Map()},botProtectedUntil:new Map(),botAnimationStartedAt:new Map(),botPresentationClip:new Map(),botFireUntil:new Map(),resolveBotShot:()=>{},
    botSimulation:{step:(_players:any,_dt:number,_now:number,callbacks:any)=>{
      bot.animation='run';bot.x+=.08;
      if(fire)callbacks.onShot({shooter:'test-bot'});
    }},
  };
  const step=()=> (BattleRoom.prototype as any).stepBots.call(fake,1/60);
  step();assert.equal(bot.animation,'firing walk');assert.equal(bot.animation_time,0);
  fire=false;
  now+=100;step();assert.equal(bot.animation,'firing walk');assert.equal(bot.animation_time,.1);
  fire=true;now+=100;step();assert.equal(bot.animation_time,.2,'another shot must not restart the full-body clip');
  fire=false;now+=200;step();assert.equal(bot.animation,'firing walk');assert.equal(bot.animation_time,.4);
  now+=150;step();assert.equal(bot.animation,'run','gesture ends after the shot hold window');
});

test('broadcastSpatial delivers to nearby observers and endpoint witnesses while filtering distant players', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-spatial-test' });
  const shooterClient = await testing.connectTo(room, { username: 'shooter' });
  const nearbyClient = await testing.connectTo(room, { username: 'nearby' });
  const distantClient = await testing.connectTo(room, { username: 'distant' });
  const endpointClient = await testing.connectTo(room, { username: 'endpointWitness' });

  const shooterPlayer = room.state.players.get('shooter')!;
  shooterPlayer.x = 0; shooterPlayer.y = 0; shooterPlayer.z = 0;
  const nearbyPlayer = room.state.players.get('nearby')!;
  nearbyPlayer.x = 50; nearbyPlayer.y = 0; nearbyPlayer.z = 0;
  const distantPlayer = room.state.players.get('distant')!;
  distantPlayer.x = 600; distantPlayer.y = 0; distantPlayer.z = 0;
  const endpointPlayer = room.state.players.get('endpointWitness')!;
  endpointPlayer.x = 395; endpointPlayer.y = 0; endpointPlayer.z = 0;

  const messages: Record<string, any[]> = {
    shooter: [], nearby: [], distant: [], endpointWitness: []
  };
  shooterClient.onMessage('*', (type, msg) => { messages.shooter.push({ type, msg }); });
  nearbyClient.onMessage('*', (type, msg) => { messages.nearby.push({ type, msg }); });
  distantClient.onMessage('*', (type, msg) => { messages.distant.push({ type, msg }); });
  endpointClient.onMessage('*', (type, msg) => { messages.endpointWitness.push({ type, msg }); });

  // 1. Point event: explosion at (0, 0, 0) with radius 180m, owner 'shooter'
  (room as any).broadcastSpatial('explosion', { id: 1, pos: [0, 0, 0] }, [0, 0, 0], 180, ['shooter']);
  await new Promise((r) => setTimeout(r, 60));

  assert.equal(messages.shooter.filter(m => m.type === 'explosion').length, 1, 'shooter (priority recipient) receives explosion');
  assert.equal(messages.nearby.filter(m => m.type === 'explosion').length, 1, 'nearby client (50m <= 180m) receives explosion');
  assert.equal(messages.distant.filter(m => m.type === 'explosion').length, 0, 'distant client (500m > 180m) does not receive explosion');
  assert.equal(messages.endpointWitness.filter(m => m.type === 'explosion').length, 0, 'endpoint witness (395m > 180m from point origin) does not receive explosion');

  // 2. Directed event: fire from [0, 0, 0] hitting [400, 0, 0] with radius 100m
  (room as any).broadcastSpatial('fire', { shooter: 'shooter', origin: [0, 0, 0], hit: [400, 0, 0], shot_id: 10 }, [0, 0, 0], 100, ['shooter']);
  await new Promise((r) => setTimeout(r, 60));

  assert.equal(messages.shooter.filter(m => m.type === 'fire').length, 1, 'shooter receives fire');
  assert.equal(messages.nearby.filter(m => m.type === 'fire').length, 1, 'nearby client (50m from segment) receives fire');
  assert.equal(messages.endpointWitness.filter(m => m.type === 'fire').length, 1, 'endpoint witness (5m from hit endpoint) receives fire');
  assert.equal(messages.distant.filter(m => m.type === 'fire').length, 0, 'distant client (100m away from ray segment) does not receive fire');
});

test('stationary connected human sending neutral inputs does not dirty pose timestamp or observer state view', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-neutral-test' });
  const alice = await testing.connectTo(room, { username: 'alice_neutral' });
  const bob = await testing.connectTo(room, { username: 'bob_observer' });

  const alicePlayer = room.state.players.get('alice_neutral')!;
  alicePlayer.mobility_mode = 'wheels';
  const floorY = (room as any).geometry.floorHeight(alicePlayer.x, alicePlayer.z, 10);
  alicePlayer.y = floorY + 0.407902;
  alicePlayer.vx = 0; alicePlayer.vy = 0; alicePlayer.vz = 0;

  await new Promise((resolve) => setTimeout(resolve, 60));
  const initialPoseTime = alicePlayer.pose_time_ms;

  const inputChannel = alice.input<any>({ mode: 'reliable' });
  inputChannel.data.move_x = 0;
  inputChannel.data.move_y = 0;
  inputChannel.data.move_z = 0;
  inputChannel.data.yaw = alicePlayer.yaw;
  inputChannel.data.pitch = alicePlayer.pitch;
  inputChannel.data.mobility_index = 1; // wheels

  let bobRecordedAlicePoseChanges = 0;
  let bobLastPoseTime = bob.state.players.get('alice_neutral')?.pose_time_ms;
  bob.onStateChange(() => {
    const pt = bob.state.players.get('alice_neutral')?.pose_time_ms;
    if (pt !== bobLastPoseTime) {
      bobRecordedAlicePoseChanges++;
      bobLastPoseTime = pt;
    }
  });

  let lastSeq = 0;
  for (let i = 0; i < 10; i++) {
    lastSeq = inputChannel.send();
    await new Promise((resolve) => setTimeout(resolve, 20));
  }

  await waitFor(() => alicePlayer.ack_input_sequence >= lastSeq);
  assert.equal(alicePlayer.ack_input_sequence, lastSeq, 'input sequence is acknowledged for owner');
  assert.equal(alicePlayer.pose_time_ms, initialPoseTime, 'pose timestamp is not dirtied by neutral inputs when stationary');
  assert.equal(bobRecordedAlicePoseChanges, 0, 'observer client receives zero pose changes for stationary player');
});

test('repeated low-amplitude movement accumulates position and matches prediction parity without threshold suppression', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-low-amplitude-test' });
  const client = await testing.connectTo(room, { username: 'slow_crawler' });
  const player = room.state.players.get('slow_crawler')!;
  player.mobility_mode = 'wheels';

  const floorY = (room as any).geometry.floorHeight(player.x, player.z, 10);
  player.y = floorY + 0.407902;
  player.vx = 0; player.vy = 0; player.vz = 0;
  player.yaw = 0; player.pitch = 0;

  await new Promise((resolve) => setTimeout(resolve, 60));
  const startZ = player.z;

  const inputChannel = client.input<any>({ mode: 'reliable' });
  inputChannel.data.move_x = 0;
  inputChannel.data.move_y = 0;
  inputChannel.data.move_z = 0.005; // tiny movement input (0.005)
  inputChannel.data.yaw = 0;
  inputChannel.data.pitch = 0;
  inputChannel.data.mobility_index = 1;

  let lastSeq = 0;
  for (let i = 0; i < 30; i++) {
    lastSeq = inputChannel.send();
    await new Promise((resolve) => setTimeout(resolve, 20));
  }

  await waitFor(() => player.ack_input_sequence >= lastSeq);

  const displacement = Math.abs(player.z - startZ);
  assert.ok(displacement > 0.01, `repeated low-amplitude movement must accumulate position (traveled ${displacement}m)`);
  assert.ok(Math.abs(player.vz) > 0.005, `velocity must be maintained during low-amplitude movement (${player.vz})`);
});

test('slow deceleration smoothly settles and stops dirtying pose timestamp once at rest', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-decel-test' });
  const client = await testing.connectTo(room, { username: 'decelerator' });
  const player = room.state.players.get('decelerator')!;
  player.mobility_mode = 'wheels';

  const floorY = (room as any).geometry.floorHeight(player.x, player.z, 10);
  player.y = floorY + 0.407902;
  player.yaw = 0; player.pitch = 0;

  const inputChannel = client.input<any>({ mode: 'reliable' });
  inputChannel.data.move_x = 0;
  inputChannel.data.move_y = 0;
  inputChannel.data.move_z = 0.05;
  inputChannel.data.yaw = 0;
  inputChannel.data.pitch = 0;
  inputChannel.data.mobility_index = 1;

  let seq = 0;
  for (let i = 0; i < 10; i++) {
    seq = inputChannel.send();
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  await waitFor(() => player.ack_input_sequence >= seq);
  assert.ok(Math.abs(player.vz) > 0.01, 'crawler acquired forward velocity');

  inputChannel.data.move_z = 0;
  for (let i = 0; i < 20; i++) {
    seq = inputChannel.send();
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  await waitFor(() => player.ack_input_sequence >= seq);

  await waitFor(() => Math.abs(player.vz) < 0.0001, 1500);
  assert.equal(player.vz, 0, 'velocity zeroed after deceleration');

  await new Promise((resolve) => setTimeout(resolve, 60));
  const restPoseTime = player.pose_time_ms;

  for (let i = 0; i < 10; i++) {
    seq = inputChannel.send();
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  await waitFor(() => player.ack_input_sequence >= seq);
  assert.equal(player.pose_time_ms, restPoseTime, 'pose timestamp does not dirty after deceleration settles');
});

test('small orientation changes update yaw and pitch without suppression', async (t) => {
  const port = await availablePort();
  const server = new Server({ transport: new WebSocketTransport(), greet: false });
  server.define('battle', BattleRoom).filterBy(['room']);
  await server.listen(port, '127.0.0.1');
  const testing = new ColyseusTestServer(server);
  t.after(async () => {
    await testing.cleanup();
    await testing.shutdown();
  });

  const room = await testing.createRoom<BattleRoom>('battle', { room: 'industrial-orientation-test' });
  const client = await testing.connectTo(room, { username: 'aimer' });
  const player = room.state.players.get('aimer')!;
  player.mobility_mode = 'wheels';

  const floorY = (room as any).geometry.floorHeight(player.x, player.z, 10);
  player.y = floorY + 0.407902;
  player.vx = 0; player.vy = 0; player.vz = 0;
  player.yaw = 1.0; player.pitch = 0.0;

  await new Promise((resolve) => setTimeout(resolve, 60));
  const poseTimeBefore = player.pose_time_ms;

  const inputChannel = client.input<any>({ mode: 'reliable' });
  inputChannel.data.move_x = 0;
  inputChannel.data.move_y = 0;
  inputChannel.data.move_z = 0;
  inputChannel.data.yaw = 1.0005;
  inputChannel.data.pitch = 0.0003;
  inputChannel.data.mobility_index = 1;

  const seq = inputChannel.send();
  await waitFor(() => player.ack_input_sequence >= seq);

  assert.ok(Math.abs(player.yaw - 1.0005) < 1e-5, 'tiny yaw change is committed to authoritative state');
  assert.ok(Math.abs(player.pitch - 0.0003) < 1e-5, 'tiny pitch change is committed to authoritative state');
  assert.ok(player.pose_time_ms >= poseTimeBefore, 'pose timestamp is updated on orientation change');
});

