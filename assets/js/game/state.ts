import type {
  ConColor,
  NpcMarker,
  PartyMember,
  TargetSummary,
  WorldPoint,
} from "./types";

export interface AuthoritativeEntity {
  id: number;
  kind:
    | "player"
    | "npc"
    | "hireling"
    | "corpse"
    | "loot"
    | "anchor"
    | "unknown";
  name: string;
  class_id: string | null;
  npc_id: string | null;
  level: number;
  x: number;
  z: number;
  hp: number;
  max_hp: number;
  resource: number;
  max_resource: number;
  target_id: number | null;
  group_id: string | null;
  interaction_id: string | null;
  con_color: ConColor;
  ultra_rare: boolean;
  dead: boolean;
  spirit: boolean;
  statuses: string[];
}

export interface AuthoritativeWorldState {
  networkId: number | null;
  serverTick: number;
  baselineTick: number;
  zoneId: string | null;
  instanceId: string | null;
  entities: ReadonlyMap<number, AuthoritativeEntity>;
}

type CoordinateTransform = (point: {x: number; z: number}) => WorldPoint;

const ENTITY_KINDS = new Set([
  "player",
  "npc",
  "hireling",
  "corpse",
  "loot",
  "anchor",
]);

const CLASS_NAMES: Record<string, string> = {
  vanguard: "Vanguard",
  cleric: "Cleric",
  rogue: "Rogue",
  ranger: "Ranger",
  wizard: "Wizard",
  druid: "Druid",
  enchanter: "Enchanter",
};

export function emptyWorldState(): AuthoritativeWorldState {
  return {
    networkId: null,
    serverTick: 0,
    baselineTick: 0,
    zoneId: null,
    instanceId: null,
    entities: new Map(),
  };
}

export function rebindNetworkId(
  state: AuthoritativeWorldState,
  networkId: number,
): AuthoritativeWorldState {
  if (!Number.isSafeInteger(networkId) || networkId <= 0) return state;
  return {...state, networkId};
}

export function applyServerMessage(
  state: AuthoritativeWorldState,
  event: "JoinSnapshot" | "FullSnapshot" | "StateDelta",
  payload: unknown,
): AuthoritativeWorldState {
  const message = record(payload);
  if (!message) return state;

  if (event === "JoinSnapshot") {
    const networkId = integer(message.network_id);
    const snapshot = record(message.snapshot);

    if (snapshot) {
      return applyFullFrame(
        {...state, networkId: networkId ?? state.networkId},
        snapshot,
      );
    }

    const reconnect = record(message.reconnect);
    const frames = reconnect && Array.isArray(reconnect.frames) ? reconnect.frames : [];

    return frames.reduce(
      (current, frame) => {
        const nextFrame = record(frame);
        return nextFrame ? applyFullFrame(current, nextFrame) : current;
      },
      {...state, networkId: networkId ?? state.networkId},
    );
  }

  const frame = record(message.snapshot) ?? message;
  const fullSnapshot = event === "FullSnapshot" || frame.full_snapshot === true;
  return fullSnapshot ? applyFullFrame(state, frame) : applyDeltaFrame(state, frame);
}

export function selectPlayer(
  state: AuthoritativeWorldState,
): AuthoritativeEntity | null {
  return state.networkId === null ? null : state.entities.get(state.networkId) ?? null;
}

export function selectNpcMarkers(
  state: AuthoritativeWorldState,
  toWorld: CoordinateTransform,
): NpcMarker[] {
  return [...state.entities.values()]
    .filter(
      entity =>
        (entity.kind === "npc" ||
          entity.kind === "corpse" ||
          entity.kind === "anchor") &&
        !entity.dead,
    )
    .map(entity => ({
      id: String(entity.id),
      name: entity.name,
      kind: entity.kind as "npc" | "corpse" | "anchor",
      level: entity.level,
      con: entity.con_color,
      position: toWorld(entity),
      health: Math.max(entity.hp, 0),
      maxHealth: Math.max(entity.max_hp, 1),
      rare: entity.ultra_rare,
      dead: entity.dead,
      ...((entity.interaction_id || entity.kind === "corpse")
        ? {
            interactionId:
              entity.interaction_id ??
              (entity.kind === "corpse" ? "corpse_recovery" : undefined),
          }
        : {}),
    }))
    .sort((left, right) => Number(left.id) - Number(right.id));
}

export function selectPartyMembers(
  state: AuthoritativeWorldState,
  toWorld: CoordinateTransform,
): PartyMember[] {
  const player = selectPlayer(state);
  if (!player) return [];

  return [...state.entities.values()]
    .filter(entity => {
      if (entity.id === player.id) return true;
      if (!player.group_id) return false;

      return (
        entity.group_id === player.group_id &&
        (entity.kind === "player" || entity.kind === "hireling")
      );
    })
    .map(entity => ({
      id: String(entity.id),
      name: entity.name,
      kind: entity.kind as "player" | "hireling",
      className: CLASS_NAMES[entity.class_id ?? ""] ?? "Adventurer",
      level: entity.level,
      health: percent(entity.hp, entity.max_hp),
      currentHealth: Math.max(entity.hp, 0),
      maxHealth: Math.max(entity.max_hp, 1),
      mana: percent(entity.resource, entity.max_resource),
      isHireling: entity.kind === "hireling",
      position: toWorld(entity),
    }))
    .sort((left, right) => {
      if (left.id === String(player.id)) return -1;
      if (right.id === String(player.id)) return 1;
      return left.name.localeCompare(right.name);
    });
}

export function selectTarget(
  state: AuthoritativeWorldState,
  targetId: string | null,
): TargetSummary | null {
  if (!targetId) return null;
  const parsedId = Number.parseInt(targetId, 10);
  if (!Number.isSafeInteger(parsedId)) return null;

  const entity = state.entities.get(parsedId);
  if (
    !entity ||
    !["player", "hireling", "npc", "corpse", "anchor"].includes(entity.kind)
  ) {
    return null;
  }

  const player = selectPlayer(state);
  const friendly =
    entity.kind === "player" ||
    entity.kind === "hireling"
      ? entity.id === player?.id ||
        (Boolean(player?.group_id) && entity.group_id === player?.group_id)
      : false;

  return {
    id: String(entity.id),
    name: entity.name,
    kind: entity.kind as TargetSummary["kind"],
    level: entity.level,
    con: entity.con_color,
    health: percent(entity.hp, entity.max_hp),
    currentHealth: Math.max(entity.hp, 0),
    maxHealth: Math.max(entity.max_hp, 1),
    rare: entity.ultra_rare,
    friendly,
    ...((entity.interaction_id || entity.kind === "corpse")
      ? {
          interactionId:
            entity.interaction_id ??
            (entity.kind === "corpse" ? "corpse_recovery" : undefined),
        }
      : {}),
  };
}

export function percent(value: number, maximum: number): number {
  if (!Number.isFinite(value) || !Number.isFinite(maximum) || maximum <= 0) return 0;
  return Math.round(Math.min(100, Math.max(0, (value / maximum) * 100)));
}

function applyFullFrame(
  state: AuthoritativeWorldState,
  frame: Record<string, unknown>,
): AuthoritativeWorldState {
  const serverTick = integer(frame.server_tick);
  if (serverTick === null) return state;

  const entities = new Map<number, AuthoritativeEntity>();
  const rawEntities = Array.isArray(frame.entities) ? frame.entities : [];

  for (const rawEntity of rawEntities) {
    const entity = normalizeEntity(rawEntity);
    if (entity) entities.set(entity.id, entity);
  }

  return {
    networkId: state.networkId,
    serverTick,
    baselineTick: integer(frame.baseline_tick) ?? serverTick,
    zoneId: text(frame.zone_id) ?? state.zoneId,
    instanceId: text(frame.instance_id) ?? state.instanceId,
    entities,
  };
}

function applyDeltaFrame(
  state: AuthoritativeWorldState,
  frame: Record<string, unknown>,
): AuthoritativeWorldState {
  const serverTick = integer(frame.server_tick);
  if (serverTick === null || serverTick <= state.serverTick) return state;

  const entities = new Map(state.entities);
  const rawEntities = Array.isArray(frame.entities) ? frame.entities : [];

  for (const rawEntity of rawEntities) {
    const rawRecord = record(rawEntity);
    const id = rawRecord ? integer(rawRecord.id) : null;
    const entity = normalizeEntity(rawEntity, id === null ? undefined : entities.get(id));
    if (entity) entities.set(entity.id, entity);
  }

  if (Array.isArray(frame.removed_entity_ids)) {
    for (const rawId of frame.removed_entity_ids) {
      const id = integer(rawId);
      if (id !== null) entities.delete(id);
    }
  }

  return {
    ...state,
    serverTick,
    baselineTick: integer(frame.baseline_tick) ?? state.serverTick,
    zoneId: text(frame.zone_id) ?? state.zoneId,
    instanceId: text(frame.instance_id) ?? state.instanceId,
    entities,
  };
}

function normalizeEntity(
  value: unknown,
  previous?: AuthoritativeEntity,
): AuthoritativeEntity | null {
  const entity = record(value);
  if (!entity) return null;

  const id = integer(entity.id);
  if (id === null || id <= 0) return null;

  const kindValue = text(entity.kind);
  const kind =
    kindValue && ENTITY_KINDS.has(kindValue)
      ? (kindValue as AuthoritativeEntity["kind"])
      : previous?.kind ?? "unknown";

  return {
    id,
    kind,
    name: text(entity.name) ?? previous?.name ?? "Unknown",
    class_id: nullableText(entity.class_id, previous?.class_id ?? null),
    npc_id: nullableText(entity.npc_id, previous?.npc_id ?? null),
    level: integer(entity.level) ?? previous?.level ?? 1,
    x: integer(entity.x) ?? previous?.x ?? 0,
    z: integer(entity.z) ?? previous?.z ?? 0,
    hp: integer(entity.hp) ?? previous?.hp ?? 0,
    max_hp: integer(entity.max_hp) ?? previous?.max_hp ?? 1,
    resource: integer(entity.resource) ?? previous?.resource ?? 0,
    max_resource: integer(entity.max_resource) ?? previous?.max_resource ?? 1,
    target_id: nullableInteger(entity.target_id, previous?.target_id ?? null),
    group_id: nullableText(entity.group_id, previous?.group_id ?? null),
    interaction_id: nullableText(
      entity.interaction_id,
      previous?.interaction_id ?? null,
    ),
    con_color: normalizeConColor(entity.con_color, previous?.con_color),
    ultra_rare: boolean(entity.ultra_rare) ?? previous?.ultra_rare ?? false,
    dead: boolean(entity.dead) ?? previous?.dead ?? false,
    spirit: boolean(entity.spirit) ?? previous?.spirit ?? false,
    statuses: stringArray(entity.statuses) ?? previous?.statuses ?? [],
  };
}

function normalizeConColor(value: unknown, fallback: ConColor = "yellow"): ConColor {
  const color = text(value)?.replace("_", "-");

  switch (color) {
    case "green":
    case "light-blue":
    case "blue":
    case "yellow":
    case "red":
    case "purple":
    case "orange":
      return color;
    default:
      return fallback;
  }
}

function record(value: unknown): Record<string, unknown> | null {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function integer(value: unknown): number | null {
  return typeof value === "number" && Number.isSafeInteger(value) ? value : null;
}

function nullableInteger(value: unknown, fallback: number | null): number | null {
  if (value === null) return null;
  return integer(value) ?? fallback;
}

function text(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function nullableText(value: unknown, fallback: string | null): string | null {
  if (value === null) return null;
  return text(value) ?? fallback;
}

function boolean(value: unknown): boolean | null {
  return typeof value === "boolean" ? value : null;
}

function stringArray(value: unknown): string[] | null {
  if (!Array.isArray(value)) return null;
  return value.filter((item): item is string => typeof item === "string");
}
