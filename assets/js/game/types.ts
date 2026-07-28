export type ConnectionStatus = "connecting" | "online" | "demo";

export type ConColor =
  | "green"
  | "light-blue"
  | "blue"
  | "yellow"
  | "red"
  | "purple"
  | "orange";

export interface WorldPoint {
  x: number;
  z: number;
}

export interface AbilityDefinition {
  id: string;
  key: "Q" | "W" | "E" | "R";
  name: string;
  description: string;
  icon: string;
  cooldown: number;
  resource: number;
  targeting: "target" | "ground" | "self" | "cone";
}

export interface ClassDefinition {
  id: string;
  name: string;
  role: string;
  accent: string;
  abilities: AbilityDefinition[];
}

export interface PartyMember {
  id: string;
  name: string;
  className: string;
  kind: "player" | "hireling";
  level: number;
  health: number;
  currentHealth: number;
  maxHealth: number;
  mana: number;
  isHireling?: boolean;
  position: WorldPoint;
}

export interface NpcMarker {
  id: string;
  name: string;
  kind: "npc" | "corpse" | "anchor";
  level: number;
  con: ConColor;
  position: WorldPoint;
  health: number;
  maxHealth: number;
  rare?: boolean;
  dead?: boolean;
  interactionId?: string;
}

export interface QuestSummary {
  id: string;
  title: string;
  description: string;
  current: number;
  goal: number;
  location: string;
  status?: "active" | "completed" | "abandoned";
}

export interface QuestMapArea {
  center: WorldPoint;
  radius: number;
  giverInteractionId?: string;
}

export interface TargetSummary {
  id: string;
  name: string;
  kind: "player" | "hireling" | "npc" | "corpse" | "anchor";
  level: number;
  con: ConColor;
  health: number;
  currentHealth: number;
  maxHealth: number;
  rare?: boolean;
  friendly?: boolean;
  interactionId?: string;
}

export type ClientCommand =
  | {type: "MoveTo"; client_seq: number; x: number; z: number}
  | {type: "Stop"; client_seq: number}
  | {type: "SelectTarget"; client_seq: number; entity_id: string}
  | {type: "BasicAttack"; client_seq: number; entity_id: string}
  | {
      type: "CastAbility";
      client_seq: number;
      ability: string;
      target_id?: string;
      x?: number;
      z?: number;
      anchor?: string;
    }
  | {type: "Interact"; client_seq: number; entity_id: string}
  | {type: "LootDecision"; client_seq: number; loot_id: string; decision: "take" | "leave"}
  | {
      type: "HirelingOrder";
      client_seq: number;
      hireling_id: string;
      order: "follow" | "hold" | "assist" | "crowd-control" | "pull" | "retreat";
    };

export type ClientCommandWithoutSequence = ClientCommand extends infer Command
  ? Command extends {client_seq: number}
    ? Omit<Command, "client_seq">
    : never
  : never;

export interface SceneCallbacks {
  onMove: (position: WorldPoint) => void;
  onTarget: (target: TargetSummary | null) => void;
  onAbility: (abilityIndex: number) => void;
  onCommand: (command: ClientCommandWithoutSequence) => void;
  onHint: (hint: string) => void;
}

export interface StarterZoneController {
  castAbility: (index: number) => void;
  reconcile: (position: WorldPoint) => void;
  recenter: () => void;
  selectNpc: (id: string) => void;
  selectPartyMember: (id: string) => void;
  syncNpcs: (npcs: NpcMarker[]) => void;
  syncParty: (members: PartyMember[]) => void;
  dispose: () => void;
}
