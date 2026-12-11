import test from 'node:test';
import assert from 'node:assert/strict';
import { PlayerState } from './schema.js';
import { DynamicSpatialIndex } from './dynamic-spatial-index.js';
import type { Vec3 } from './world-geometry.js';

function createDummyPlayer(username: string, x: number, y: number, z: number, isDead = false): PlayerState {
  const p = new PlayerState();
  p.username = username;
  p.x = x;
  p.y = y;
  p.z = z;
  p.is_dead = isDead;
  return p;
}

test('DynamicSpatialIndex maintains zero false negatives against brute-force across randomized queries', () => {
  const grid = new DynamicSpatialIndex({ cellSize: 32, crossoverThreshold: 4 });
  const players: PlayerState[] = [];

  // Generate 60 players across a 300x50x300 map volume including negative coordinates
  const rng = (seed: number) => {
    let s = seed;
    return () => {
      s = (s * 16807) % 2147483647;
      return (s - 1) / 2147483646;
    };
  };
  const rand = rng(42);

  for (let i = 0; i < 60; i++) {
    const x = (rand() - 0.5) * 300;
    const y = rand() * 40;
    const z = (rand() - 0.5) * 300;
    const isDead = i % 10 === 0; // some dead actors
    players.push(createDummyPlayer(`player_${i}`, x, y, z, isDead));
  }

  // Also place actors directly on cell borders (multiples of 32)
  players.push(createDummyPlayer('border_0', 0, 10, 0));
  players.push(createDummyPlayer('border_32', 32, 10, 32));
  players.push(createDummyPlayer('border_neg32', -32, 10, -32));
  players.push(createDummyPlayer('border_64', 64, 20, -64));

  grid.update(players, 1.8);
  assert.equal(grid.actorCount, players.filter(p => !p.is_dead).length);

  const candidateBuf: PlayerState[] = [];
  const hitRadius = 1.8;

  // Run 1,000 randomized swept segments
  for (let q = 0; q < 1000; q++) {
    const start: Vec3 = [(rand() - 0.5) * 260, rand() * 35, (rand() - 0.5) * 260];
    const dir: Vec3 = [(rand() - 0.5) * 2, (rand() - 0.5) * 0.5, (rand() - 0.5) * 2];
    const len = Math.hypot(dir[0], dir[1], dir[2]) || 1;
    const speed = 20 + rand() * 60; // 20 - 80 m/s
    const dt = 0.05; // 50ms tick
    const dist = speed * dt;
    const end: Vec3 = [
      start[0] + (dir[0] / len) * dist,
      start[1] + (dir[1] / len) * dist,
      start[2] + (dir[2] / len) * dist,
    ];

    const minX = Math.min(start[0], end[0]) - hitRadius;
    const maxX = Math.max(start[0], end[0]) + hitRadius;
    const minY = Math.min(start[1], end[1]) - hitRadius;
    const maxY = Math.max(start[1], end[1]) + hitRadius;
    const minZ = Math.min(start[2], end[2]) - hitRadius;
    const maxZ = Math.max(start[2], end[2]) + hitRadius;

    // Brute-force reference
    const expected = new Set<PlayerState>();
    for (const p of players) {
      if (p.is_dead) continue;
      // Actor bounds: p.x +/- 1.8
      if (p.x + 1.8 >= minX && p.x - 1.8 <= maxX &&
          p.y + 1.8 >= minY && p.y - 1.8 <= maxY &&
          p.z + 1.8 >= minZ && p.z - 1.8 <= maxZ) {
        expected.add(p);
      }
    }

    grid.querySweptSegment(start, end, hitRadius, candidateBuf);
    const candidateSet = new Set(candidateBuf);

    // Verify deduplication: no duplicate instances in candidateBuf
    assert.equal(candidateBuf.length, candidateSet.size, 'candidates must be deduplicated without duplicates');

    // Verify zero false negatives: EVERY actor overlapping the swept AABB must be present
    for (const exp of expected) {
      assert.ok(
        candidateSet.has(exp),
        `DynamicSpatialIndex must not miss candidate ${exp.username} at [${exp.x}, ${exp.y}, ${exp.z}] for segment [${start}]->[${end}]`
      );
    }
  }
});

test('DynamicSpatialIndex handles small room crossover and oversized query fallback', () => {
  // Crossover threshold test: small actor population bypasses grid hashing but accurately filters by AABB
  const smallGrid = new DynamicSpatialIndex({ crossoverThreshold: 4 });
  const smallPlayers = [
    createDummyPlayer('p1', 0, 0, 0),
    createDummyPlayer('p2', 100, 0, 100),
    createDummyPlayer('p3', -100, 0, -100),
  ];
  smallGrid.update(smallPlayers, 1.8);
  const out: PlayerState[] = [];
  smallGrid.queryAABB(0, 0, 0, 10, 10, 10, out);
  assert.equal(out.length, 1, 'crossover query filters actors by AABB (only p1)');
  assert.equal(out[0].username, 'p1');

  // Oversized query test: fallback to linear scan filters actors by AABB
  const bigGrid = new DynamicSpatialIndex({ cellSize: 32, maxCellsPerQuery: 8, crossoverThreshold: 1 });
  const actors = [
    createDummyPlayer('a1', 0, 0, 0),
    createDummyPlayer('a2', 150, 0, 150),
    createDummyPlayer('a3', 300, 0, 300),
  ];
  bigGrid.update(actors, 1.8);
  // Query spanning 500x500x500 meters (far exceeds maxCellsPerQuery of 8)
  bigGrid.queryAABB(-250, -100, -250, 250, 100, 250, out);
  assert.equal(out.length, 2, 'oversized query fallback filters actors by AABB (a1 and a2 inside, a3 outside)');
  assert.ok(out.some(p => p.username === 'a1'));
  assert.ok(out.some(p => p.username === 'a2'));
  assert.ok(!out.some(p => p.username === 'a3'));
});

test('DynamicSpatialIndex querySphere on 12 actors spaced 1 km apart filters distant actors for 120-200m radii', () => {
  const grid = new DynamicSpatialIndex({ cellSize: 32 });
  const actors: PlayerState[] = [];
  for (let i = 0; i < 12; i++) {
    actors.push(createDummyPlayer(`p_${i}`, i * 1000, 0, 0));
  }
  grid.update(actors, 1.8);
  const out: PlayerState[] = [];
  for (const radius of [120, 140, 160, 180, 200]) {
    grid.querySphere([0, 0, 0], radius, out);
    assert.equal(out.length, 1, `radius ${radius}m must only return actor at origin, not all 12 actors`);
    assert.equal(out[0].username, 'p_0');
  }
});

test('DynamicSpatialIndex queryAABB rejects hash collisions mapping to identical bucket', () => {
  const grid = new DynamicSpatialIndex({ cellSize: 32, tableSize: 16 }); // small table to force collisions
  const p1 = createDummyPlayer('p1', 0, 0, 0);
  let collisionX = 3200;
  while ((grid as any).cellHash(0, 0, 0) !== (grid as any).cellHash(collisionX / 32, 0, 0)) {
    collisionX += 32;
  }
  const p2 = createDummyPlayer('p2', collisionX, 0, 0);
  grid.update([p1, p2], 1.8);

  const out: PlayerState[] = [];
  grid.queryAABB(-10, -10, -10, 10, 10, 10, out);
  assert.equal(out.length, 1, 'must reject candidate from collision bucket outside query AABB');
  assert.equal(out[0].username, 'p1');
});

test('DynamicSpatialIndex querySphere correctly bounds spherical guidance queries', () => {
  const grid = new DynamicSpatialIndex({ cellSize: 32, crossoverThreshold: 1 });
  const center: Vec3 = [50, 10, 50];
  const inside = createDummyPlayer('inside', 60, 12, 60); // dist ~14.28m
  const outside = createDummyPlayer('outside', 200, 10, 200); // dist ~212m
  grid.update([inside, outside], 1.8);

  const out: PlayerState[] = [];
  grid.querySphere(center, 40, out);
  assert.ok(out.includes(inside), 'inside player must be in candidate list');
  assert.ok(!out.includes(outside), 'distant outside player must be culled');
});

test('DynamicSpatialIndex dramatically reduces candidate evaluations compared to full scan', () => {
  const grid = new DynamicSpatialIndex({ cellSize: 32, crossoverThreshold: 4 });
  const players: PlayerState[] = [];
  const rng = (seed: number) => {
    let s = seed;
    return () => {
      s = (s * 16807) % 2147483647;
      return (s - 1) / 2147483646;
    };
  };
  const rand = rng(12345);

  // 64 players on a 400x400 map
  for (let i = 0; i < 64; i++) {
    players.push(createDummyPlayer(`p_${i}`, (rand() - 0.5) * 400, rand() * 20, (rand() - 0.5) * 400));
  }
  grid.update(players, 1.8);

  const candidates: PlayerState[] = [];
  let totalCandidates = 0;
  const queries = 200;

  for (let i = 0; i < queries; i++) {
    const start: Vec3 = [(rand() - 0.5) * 350, 10, (rand() - 0.5) * 350];
    const end: Vec3 = [start[0] + (rand() - 0.5) * 10, start[1] + (rand() - 0.5) * 2, start[2] + (rand() - 0.5) * 10];
    grid.querySweptSegment(start, end, 1.8, candidates);
    totalCandidates += candidates.length;
  }

  const avgCandidates = totalCandidates / queries;
  // Out of 64 players, the local swept query should on average evaluate fewer than 5 candidates!
  assert.ok(avgCandidates < 5, `average candidates (${avgCandidates}) should be far less than full population (64)`);
});

test('DynamicSpatialIndex honors custom defaultRadius, rejects non-finite/inverted bounds, and survives queryGeneration wraparound', () => {
  const index = new DynamicSpatialIndex({ cellSize: 4, tableSize: 64, crossoverThreshold: 0 });
  const largeActor = createDummyPlayer('large', 10, 0, 0);
  const badActor = createDummyPlayer('bad', Number.NaN, 0, 0);
  index.update([largeActor, badActor], 3.5);

  const out: PlayerState[] = [];
  // Non-finite actor excluded
  assert.equal(index.actorCount, 1);

  // Query near edge of 3.5m radius (at x = 6.7, distance 3.3 < 3.5) must find largeActor
  index.queryAABB(6.6, -0.5, -0.5, 6.8, 0.5, 0.5, out);
  assert.deepEqual(out.map((p) => p.username), ['large']);

  index.querySphere([6.6, 0, 0], 0.1, out);
  assert.deepEqual(out.map((p) => p.username), ['large']);

  // Inverted or non-finite AABB returns empty safely
  index.queryAABB(5, 0, 0, 4, 1, 1, out);
  assert.equal(out.length, 0);
  index.queryAABB(Number.NaN, 0, 0, 10, 1, 1, out);
  assert.equal(out.length, 0);

  // Simulate queryGeneration wraparound when actor already has _spatialStamp = 1
  (largeActor as any)._spatialStamp = 1;
  (index as any).queryGeneration = 0x7ffffffe;
  index.queryAABB(9, -1, -1, 11, 1, 1, out);
  assert.deepEqual(out.map((p) => p.username), ['large']);
});

