import type { PlayerState } from './schema.js';
import type { Vec3 } from './world-geometry.js';

export interface DynamicSpatialIndexOptions {
  cellSize?: number;
  tableSize?: number;
  crossoverThreshold?: number;
  maxCellsPerQuery?: number;
}

/**
 * High-performance, zero-allocation spatial hash index for dynamic actors.
 * Eliminates O(M * P) missile/guidance sweeps across large player populations.
 *
 * Characteristics:
 * - 3D integer cell coordinate hashing without string keys or per-query heap allocations.
 * - Generation-stamped deduplication avoiding per-query Set allocations.
 * - Active bucket tracking for O(active_cells) clear between simulation ticks.
 * - Conservative bounding: guarantees zero false negatives across cell boundaries and sweeps.
 * - Crossover threshold: passes through small rooms (<= crossoverThreshold) directly with minimal overhead.
 * - Oversized query fallback: falls back to full scan when query volume spans excessive cells.
 */
export class DynamicSpatialIndex {
  public readonly cellSize: number;
  public readonly tableSize: number;
  public readonly mask: number;
  public readonly crossoverThreshold: number;
  public readonly maxCellsPerQuery: number;

  private readonly buckets: PlayerState[][];
  private readonly activeBuckets: number[] = [];
  private readonly activeActors: PlayerState[] = [];
  private actorRadius = 1.8;
  private queryGeneration = 1;

  constructor(options: DynamicSpatialIndexOptions = {}) {
    this.cellSize = options.cellSize ?? 32;
    // Table size must be a power of 2 for bitmask hashing
    const rawTableSize = options.tableSize ?? 1024;
    this.tableSize = (rawTableSize > 0 && (rawTableSize & (rawTableSize - 1)) === 0) ? rawTableSize : 1024;
    this.mask = this.tableSize - 1;
    this.crossoverThreshold = options.crossoverThreshold ?? 8;
    this.maxCellsPerQuery = options.maxCellsPerQuery ?? 64;

    this.buckets = new Array(this.tableSize);
    for (let i = 0; i < this.tableSize; i++) {
      this.buckets[i] = [];
    }
  }

  private cellHash(cx: number, cy: number, cz: number): number {
    const h = (cx * 73856093) ^ (cy * 19349663) ^ (cz * 83492791);
    return ((h ^ (h >>> 16)) >>> 0) & this.mask;
  }

  /**
   * Clears previous index and rebuilds with live active actors.
   * Runs in O(occupied_cells + active_actors) time without allocating arrays.
   */
  public update(players: Iterable<PlayerState>, defaultRadius: number = 1.8): void {
    // Clear previously occupied buckets
    const active = this.activeBuckets;
    const buckets = this.buckets;
    for (let i = 0; i < active.length; i++) {
      buckets[active[i]].length = 0;
    }
    active.length = 0;
    this.activeActors.length = 0;

    const cellSize = this.cellSize;
    const r = Number.isFinite(defaultRadius) && defaultRadius >= 0 ? defaultRadius : 1.8;
    this.actorRadius = r;
    for (const player of players) {
      if (player.is_dead) continue;
      const px = player.x;
      const py = player.y;
      const pz = player.z;
      if (!Number.isFinite(px) || !Number.isFinite(py) || !Number.isFinite(pz)) continue;
      this.activeActors.push(player);

      const minCX = Math.floor((px - r) / cellSize);
      const maxCX = Math.floor((px + r) / cellSize);
      const minCY = Math.floor((py - r) / cellSize);
      const maxCY = Math.floor((py + r) / cellSize);
      const minCZ = Math.floor((pz - r) / cellSize);
      const maxCZ = Math.floor((pz + r) / cellSize);

      for (let cx = minCX; cx <= maxCX; cx++) {
        for (let cy = minCY; cy <= maxCY; cy++) {
          for (let cz = minCZ; cz <= maxCZ; cz++) {
            const h = this.cellHash(cx, cy, cz);
            const bucket = buckets[h];
            if (bucket.length === 0) {
              active.push(h);
            }
            bucket.push(player);
          }
        }
      }
    }
  }

  public get actorCount(): number {
    return this.activeActors.length;
  }

  /**
   * Queries actors overlapping an axis-aligned bounding box.
   * Writes candidates into `outCandidates` and returns candidate count.
   */
  public queryAABB(
    minX: number, minY: number, minZ: number,
    maxX: number, maxY: number, maxZ: number,
    outCandidates: PlayerState[]
  ): PlayerState[] {
    outCandidates.length = 0;
    const actorCount = this.activeActors.length;
    if (actorCount === 0) return outCandidates;
    if (!Number.isFinite(minX) || !Number.isFinite(minY) || !Number.isFinite(minZ) ||
        !Number.isFinite(maxX) || !Number.isFinite(maxY) || !Number.isFinite(maxZ) ||
        minX > maxX || minY > maxY || minZ > maxZ) {
      return outCandidates;
    }

    const r = this.actorRadius;

    // Small-room fast path: bypass hashing when total actor population is below threshold
    if (actorCount <= this.crossoverThreshold) {
      for (let i = 0; i < actorCount; i++) {
        const p = this.activeActors[i];
        if (p.x + r >= minX && p.x - r <= maxX &&
            p.y + r >= minY && p.y - r <= maxY &&
            p.z + r >= minZ && p.z - r <= maxZ) {
          outCandidates.push(p);
        }
      }
      return outCandidates;
    }

    const cellSize = this.cellSize;
    const minCX = Math.floor(minX / cellSize);
    const maxCX = Math.floor(maxX / cellSize);
    const minCY = Math.floor(minY / cellSize);
    const maxCY = Math.floor(maxY / cellSize);
    const minCZ = Math.floor(minZ / cellSize);
    const maxCZ = Math.floor(maxZ / cellSize);

    const cellSpan = (maxCX - minCX + 1) * (maxCY - minCY + 1) * (maxCZ - minCZ + 1);
    // Oversized query fallback: if query spans too many cells, linear scan with AABB check
    if (cellSpan > this.maxCellsPerQuery || cellSpan <= 0) {
      for (let i = 0; i < actorCount; i++) {
        const p = this.activeActors[i];
        if (p.x + r >= minX && p.x - r <= maxX &&
            p.y + r >= minY && p.y - r <= maxY &&
            p.z + r >= minZ && p.z - r <= maxZ) {
          outCandidates.push(p);
        }
      }
      return outCandidates;
    }

    // Increment stamp for generation-based deduplication
    let stamp = ++this.queryGeneration;
    if (stamp >= 0x7fffffff) {
      for (let i = 0; i < actorCount; i++) {
        (this.activeActors[i] as any)._spatialStamp = 0;
      }
      this.queryGeneration = 1;
      stamp = 1;
    }

    const buckets = this.buckets;
    for (let cx = minCX; cx <= maxCX; cx++) {
      for (let cy = minCY; cy <= maxCY; cy++) {
        for (let cz = minCZ; cz <= maxCZ; cz++) {
          const h = this.cellHash(cx, cy, cz);
          const bucket = buckets[h];
          const len = bucket.length;
          for (let i = 0; i < len; i++) {
            const p = bucket[i];
            if ((p as any)._spatialStamp !== stamp) {
              (p as any)._spatialStamp = stamp;
              // Guard against hash collisions: verify candidate actually overlaps query AABB
              if (p.x + r >= minX && p.x - r <= maxX &&
                  p.y + r >= minY && p.y - r <= maxY &&
                  p.z + r >= minZ && p.z - r <= maxZ) {
                outCandidates.push(p);
              }
            }
          }
        }
      }
    }
    return outCandidates;
  }

  /**
   * Queries actors overlapping a swept segment expanded by expandRadius.
   */
  public querySweptSegment(
    start: Vec3,
    end: Vec3,
    expandRadius: number,
    outCandidates: PlayerState[]
  ): PlayerState[] {
    const minX = Math.min(start[0], end[0]) - expandRadius;
    const maxX = Math.max(start[0], end[0]) + expandRadius;
    const minY = Math.min(start[1], end[1]) - expandRadius;
    const maxY = Math.max(start[1], end[1]) + expandRadius;
    const minZ = Math.min(start[2], end[2]) - expandRadius;
    const maxZ = Math.max(start[2], end[2]) + expandRadius;
    return this.queryAABB(minX, minY, minZ, maxX, maxY, maxZ, outCandidates);
  }

  /**
   * Queries actors overlapping a sphere of given center and radius.
   */
  public querySphere(
    center: Vec3,
    radius: number,
    outCandidates: PlayerState[]
  ): PlayerState[] {
    const minX = center[0] - radius;
    const maxX = center[0] + radius;
    const minY = center[1] - radius;
    const maxY = center[1] + radius;
    const minZ = center[2] - radius;
    const maxZ = center[2] + radius;
    this.queryAABB(minX, minY, minZ, maxX, maxY, maxZ, outCandidates);

    // Filter candidates by exact sphere distance: candidate bounding sphere overlaps query sphere
    const r = this.actorRadius;
    const maxDist = radius + r;
    const maxDistSq = maxDist * maxDist;
    let writeIdx = 0;
    const len = outCandidates.length;
    for (let i = 0; i < len; i++) {
      const p = outCandidates[i];
      const dx = p.x - center[0];
      const dy = p.y - center[1];
      const dz = p.z - center[2];
      if (dx * dx + dy * dy + dz * dz <= maxDistSq) {
        outCandidates[writeIdx++] = p;
      }
    }
    outCandidates.length = writeIdx;
    return outCandidates;
  }
}
