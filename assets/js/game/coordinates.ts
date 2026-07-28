import type {WorldPoint} from "./types";

/**
 * The rendered starter zone uses metres while the fixed-step simulation uses
 * integer centimetres. Keeping the transform explicit lets the client predict
 * in scene space without ever sending floating-point positions to the server.
 */
const CENTIMETRES_PER_WORLD_UNIT = 100;
const SERVER_ORIGIN_X = 4_300;
const SERVER_ORIGIN_Z = 36_600;

export function worldToServerCentimetres(
  point: WorldPoint,
): {x: number; z: number} {
  return {
    x: Math.round(point.x * CENTIMETRES_PER_WORLD_UNIT + SERVER_ORIGIN_X),
    z: Math.round(point.z * CENTIMETRES_PER_WORLD_UNIT + SERVER_ORIGIN_Z),
  };
}

export function serverCentimetresToWorld(
  point: {x: number; z: number},
): WorldPoint {
  return {
    x: (point.x - SERVER_ORIGIN_X) / CENTIMETRES_PER_WORLD_UNIT,
    z: (point.z - SERVER_ORIGIN_Z) / CENTIMETRES_PER_WORLD_UNIT,
  };
}
