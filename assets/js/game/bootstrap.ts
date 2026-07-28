export type GameActionMethod = "POST" | "DELETE";

export interface GameApiAction {
  method: GameActionMethod;
  path: string;
  body?: Record<string, unknown>;
}

export interface DurableCharacter {
  id: string;
  name: string;
  class_key: string;
  level: number;
  experience: number;
  experience_debt: number;
  coin: number;
  zone_key: string;
  position: {x: number; y: number; z: number};
  bind_zone_key: string;
  unlocked_anchors: string[];
}

export interface DurablePartyMember {
  character: DurableCharacter;
  role: string;
  joined_at: string | null;
}

export interface DurableHireling {
  id: string;
  entity_id: number | null;
  npc_key: string;
  name: string | null;
  class_key: string | null;
  role_key: string;
  status: "active" | "grace" | "dismissed";
  periodic_fee: number;
  next_charge_at: string | null;
  dismiss_at: string | null;
  actions: {
    dismiss: GameApiAction;
  };
}

export interface DurableParty {
  id: string;
  leader_character_id: string;
  capacity: number;
  members: DurablePartyMember[];
  hirelings: DurableHireling[];
}

export interface RecruiterOffering {
  id: string;
  name: string;
  class_key: string;
  role_key: string;
  periodic_fee: number;
  summary: string;
  action: GameApiAction;
}

export interface DurableRecruiter {
  id: string;
  name: string;
  zone_key: string;
  position: {x: number; z: number};
  radius: number;
  qualified: boolean;
  unavailable_reason: string | null;
  billing_period_seconds: number;
  offerings: RecruiterOffering[];
}

export interface DurableItem {
  id: string;
  template_key: string;
  quantity: number;
  durability: number | null;
  container_capacity: number | null;
  metadata: Record<string, unknown>;
  actions: Partial<Record<"move" | "drop" | "destroy", GameApiAction>>;
  contents?: DurableBagContent[];
}

export interface ItemMoveDestination {
  location: "equipment" | "bag" | "bag_content" | "inventory";
  equipment_slot?: string;
  container_item_id?: string;
  slot_index?: number;
}

export interface ItemMoveContract {
  method: "POST";
  path_template: string;
  body: {
    destination: Record<string, unknown>;
  };
}

export interface DurableEquipmentSlot {
  slot: string;
  item: DurableItem | null;
}

export interface DurableBagContent {
  slot_index: number;
  item: DurableItem;
}

export interface DurableBagSlot {
  slot_index: number;
  bag: DurableItem | null;
}

export interface DurableInventory {
  equipment: DurableEquipmentSlot[];
  bags: DurableBagSlot[];
  equipment_slot_count: number;
  bag_slot_count: number;
  move_contract: ItemMoveContract;
}

export interface DurableQuest {
  id: string;
  quest_key: string;
  status: "active" | "completed" | "abandoned";
  objectives: Record<string, unknown>;
  completed_at: string | null;
}

export interface DurableLootOffer {
  id: string;
  source_key: string;
  template_key: string;
  status: string;
  offered_at: string | null;
  releases_at: string | null;
  decided_at: string | null;
  actions: {
    take: GameApiAction;
    leave: GameApiAction;
  };
}

export interface DurablePublicLoot {
  id: string;
  item_instance_id: string;
  item: DurableItem | null;
  zone_key: string;
  zone_instance_key: string;
  position: {x: number; y: number; z: number};
  owner_until: string | null;
  expires_at: string | null;
  actions: {
    claim: GameApiAction;
  };
}

export interface DurableZoneAssignment {
  zone_key: string;
  zone_instance_key: string;
  status: string;
  fencing_generation: number;
  checkpoint: Record<string, unknown>;
  checkpointed_at: string | null;
}

export interface GameBootstrap {
  api_version: number;
  server_time: string;
  session: {
    socket_path: string;
    protocol_version: number;
  };
  character: DurableCharacter;
  zone_assignment: DurableZoneAssignment | null;
  party: DurableParty | null;
  recruiter: DurableRecruiter;
  inventory: DurableInventory;
  quests: DurableQuest[];
  pending_loot: DurableLootOffer[];
  public_loot: DurablePublicLoot[];
}

export class GameApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly details: Record<string, unknown>;

  constructor(
    status: number,
    code: string,
    details: Record<string, unknown> = {},
  ) {
    super(code.replaceAll("_", " "));
    this.name = "GameApiError";
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

type Fetcher = (
  input: RequestInfo | URL,
  init?: RequestInit,
) => Promise<Response>;

export async function fetchGameBootstrap(
  signal?: AbortSignal,
  fetcher: Fetcher = fetch,
): Promise<GameBootstrap> {
  const response = await fetcher("/api/game/bootstrap", {
    method: "GET",
    credentials: "same-origin",
    headers: {accept: "application/json"},
    signal,
  });
  const payload = await responsePayload(response);

  if (!response.ok) throw apiError(response.status, payload);
  return parseGameBootstrap(payload);
}

export async function performGameAction(
  action: GameApiAction,
  csrfToken: string,
  bodyOverride?: Record<string, unknown>,
  fetcher: Fetcher = fetch,
): Promise<unknown> {
  assertAction(action);

  const response = await fetcher(action.path, {
    method: action.method,
    credentials: "same-origin",
    headers: {
      accept: "application/json",
      "content-type": "application/json",
      "x-csrf-token": csrfToken,
    },
    body: JSON.stringify(bodyOverride ?? action.body ?? {}),
  });
  const payload = await responsePayload(response);

  if (!response.ok) throw apiError(response.status, payload);
  return payload;
}

export function csrfTokenFromPage(
  root: Pick<Document, "querySelector"> = document,
): string | null {
  return root.querySelector<HTMLMetaElement>("meta[name='csrf-token']")?.content ?? null;
}

export function parseGameBootstrap(payload: unknown): GameBootstrap {
  const root = requiredRecord(payload, "bootstrap");

  if (integer(root.api_version) !== 1) {
    throw new Error("Unsupported game bootstrap version");
  }

  const character = parseCharacter(root.character);
  const inventory = requiredRecord(root.inventory, "inventory");
  const session = requiredRecord(root.session, "session");

  return {
    api_version: 1,
    server_time: text(root.server_time, "server_time"),
    session: {
      socket_path: text(session.socket_path, "session.socket_path"),
      protocol_version: integer(session.protocol_version, "session.protocol_version"),
    },
    character,
    zone_assignment:
      root.zone_assignment === null
        ? null
        : parseZoneAssignment(root.zone_assignment),
    party: root.party === null ? null : parseParty(root.party),
    recruiter: parseRecruiter(root.recruiter),
    inventory: {
      equipment: array(inventory.equipment, "inventory.equipment").map(
        (entry, index) => {
          const slot = requiredRecord(entry, `inventory.equipment[${index}]`);
          return {
            slot: text(slot.slot, `inventory.equipment[${index}].slot`),
            item: slot.item === null ? null : parseItem(slot.item),
          };
        },
      ),
      bags: array(inventory.bags, "inventory.bags").map((entry, index) => {
        const slot = requiredRecord(entry, `inventory.bags[${index}]`);
        return {
          slot_index: integer(
            slot.slot_index,
            `inventory.bags[${index}].slot_index`,
          ),
          bag: slot.bag === null ? null : parseItem(slot.bag, true),
        };
      }),
      equipment_slot_count: integer(
        inventory.equipment_slot_count,
        "inventory.equipment_slot_count",
      ),
      bag_slot_count: integer(
        inventory.bag_slot_count,
        "inventory.bag_slot_count",
      ),
      move_contract: parseMoveContract(inventory.move_contract),
    },
    quests: array(root.quests, "quests").map(parseQuest),
    pending_loot: array(root.pending_loot, "pending_loot").map(parseLootOffer),
    public_loot: array(root.public_loot, "public_loot").map(parsePublicLoot),
  };
}

function parseCharacter(value: unknown): DurableCharacter {
  const character = requiredRecord(value, "character");
  const position = requiredRecord(character.position, "character.position");

  return {
    id: text(character.id, "character.id"),
    name: text(character.name, "character.name"),
    class_key: text(character.class_key, "character.class_key"),
    level: integer(character.level, "character.level"),
    experience: integer(character.experience, "character.experience"),
    experience_debt: integer(
      character.experience_debt,
      "character.experience_debt",
    ),
    coin: integer(character.coin, "character.coin"),
    zone_key: text(character.zone_key, "character.zone_key"),
    position: {
      x: integer(position.x, "character.position.x"),
      y: integer(position.y, "character.position.y"),
      z: integer(position.z, "character.position.z"),
    },
    bind_zone_key: text(character.bind_zone_key, "character.bind_zone_key"),
    unlocked_anchors: array(
      character.unlocked_anchors,
      "character.unlocked_anchors",
    ).map((anchor, index) =>
      text(anchor, `character.unlocked_anchors[${index}]`),
    ),
  };
}

function parseParty(value: unknown): DurableParty {
  const party = requiredRecord(value, "party");

  return {
    id: text(party.id, "party.id"),
    leader_character_id: text(
      party.leader_character_id,
      "party.leader_character_id",
    ),
    capacity: integer(party.capacity, "party.capacity"),
    members: array(party.members, "party.members").map((entry, index) => {
      const member = requiredRecord(entry, `party.members[${index}]`);
      return {
        character: parseCharacter(member.character),
        role: text(member.role, `party.members[${index}].role`),
        joined_at: nullableText(member.joined_at),
      };
    }),
    hirelings: array(party.hirelings, "party.hirelings").map((entry, index) => {
      const hireling = requiredRecord(entry, `party.hirelings[${index}]`);
      const status = text(hireling.status, `party.hirelings[${index}].status`);

      if (!["active", "grace", "dismissed"].includes(status)) {
        throw new Error(`Invalid party hireling status: ${status}`);
      }

      return {
        id: text(hireling.id, `party.hirelings[${index}].id`),
        entity_id: nullableInteger(hireling.entity_id),
        npc_key: text(hireling.npc_key, `party.hirelings[${index}].npc_key`),
        name: nullableText(hireling.name),
        class_key: nullableText(hireling.class_key),
        role_key: text(hireling.role_key, `party.hirelings[${index}].role_key`),
        status: status as DurableHireling["status"],
        periodic_fee: integer(
          hireling.periodic_fee,
          `party.hirelings[${index}].periodic_fee`,
        ),
        next_charge_at: nullableText(hireling.next_charge_at),
        dismiss_at: nullableText(hireling.dismiss_at),
        actions: {
          dismiss: parseAction(
            requiredRecord(
              hireling.actions,
              `party.hirelings[${index}].actions`,
            ).dismiss,
          ),
        },
      };
    }),
  };
}

function parseRecruiter(value: unknown): DurableRecruiter {
  const recruiter = requiredRecord(value, "recruiter");
  const position = requiredRecord(recruiter.position, "recruiter.position");

  return {
    id: text(recruiter.id, "recruiter.id"),
    name: text(recruiter.name, "recruiter.name"),
    zone_key: text(recruiter.zone_key, "recruiter.zone_key"),
    position: {
      x: integer(position.x, "recruiter.position.x"),
      z: integer(position.z, "recruiter.position.z"),
    },
    radius: integer(recruiter.radius, "recruiter.radius"),
    qualified: requiredBoolean(recruiter.qualified, "recruiter.qualified"),
    unavailable_reason: nullableText(recruiter.unavailable_reason),
    billing_period_seconds: integer(
      recruiter.billing_period_seconds,
      "recruiter.billing_period_seconds",
    ),
    offerings: array(recruiter.offerings, "recruiter.offerings").map(
      (entry, index) => {
        const offering = requiredRecord(entry, `recruiter.offerings[${index}]`);

        return {
          id: text(offering.id, `recruiter.offerings[${index}].id`),
          name: text(offering.name, `recruiter.offerings[${index}].name`),
          class_key: text(
            offering.class_key,
            `recruiter.offerings[${index}].class_key`,
          ),
          role_key: text(
            offering.role_key,
            `recruiter.offerings[${index}].role_key`,
          ),
          periodic_fee: integer(
            offering.periodic_fee,
            `recruiter.offerings[${index}].periodic_fee`,
          ),
          summary: text(
            offering.summary,
            `recruiter.offerings[${index}].summary`,
          ),
          action: parseAction(offering.action),
        };
      },
    ),
  };
}

function parseItem(value: unknown, withContents = false): DurableItem {
  const item = requiredRecord(value, "item");
  const actions = optionalRecord(item.actions);

  return {
    id: text(item.id, "item.id"),
    template_key: text(item.template_key, "item.template_key"),
    quantity: integer(item.quantity, "item.quantity"),
    durability: nullableInteger(item.durability),
    container_capacity: nullableInteger(item.container_capacity),
    metadata: optionalRecord(item.metadata),
    actions: {
      move: actions.move === undefined ? undefined : parseAction(actions.move),
      drop: actions.drop === undefined ? undefined : parseAction(actions.drop),
      destroy:
        actions.destroy === undefined ? undefined : parseAction(actions.destroy),
    },
    contents: withContents
      ? array(item.contents ?? [], "item.contents").map((entry, index) => {
          const content = requiredRecord(entry, `item.contents[${index}]`);
          return {
            slot_index: integer(
              content.slot_index,
              `item.contents[${index}].slot_index`,
            ),
            item: parseItem(content.item),
          };
        })
      : undefined,
  };
}

function parseMoveContract(value: unknown): ItemMoveContract {
  const contract = requiredRecord(value, "inventory.move_contract");
  const method = text(contract.method, "inventory.move_contract.method");

  if (method !== "POST") {
    throw new Error(`Unsupported item move method: ${method}`);
  }

  const body = requiredRecord(contract.body, "inventory.move_contract.body");

  return {
    method,
    path_template: text(
      contract.path_template,
      "inventory.move_contract.path_template",
    ),
    body: {
      destination: requiredRecord(
        body.destination,
        "inventory.move_contract.body.destination",
      ),
    },
  };
}

function parseQuest(value: unknown, index: number): DurableQuest {
  const quest = requiredRecord(value, `quests[${index}]`);
  const status = text(quest.status, `quests[${index}].status`);

  if (!["active", "completed", "abandoned"].includes(status)) {
    throw new Error(`Invalid quest status: ${status}`);
  }

  return {
    id: text(quest.id, `quests[${index}].id`),
    quest_key: text(quest.quest_key, `quests[${index}].quest_key`),
    status: status as DurableQuest["status"],
    objectives: optionalRecord(quest.objectives),
    completed_at: nullableText(quest.completed_at),
  };
}

function parseLootOffer(value: unknown, index: number): DurableLootOffer {
  const offer = requiredRecord(value, `pending_loot[${index}]`);
  const actions = requiredRecord(offer.actions, `pending_loot[${index}].actions`);

  return {
    id: text(offer.id, `pending_loot[${index}].id`),
    source_key: text(offer.source_key, `pending_loot[${index}].source_key`),
    template_key: text(
      offer.template_key,
      `pending_loot[${index}].template_key`,
    ),
    status: text(offer.status, `pending_loot[${index}].status`),
    offered_at: nullableText(offer.offered_at),
    releases_at: nullableText(offer.releases_at),
    decided_at: nullableText(offer.decided_at),
    actions: {
      take: parseAction(actions.take),
      leave: parseAction(actions.leave),
    },
  };
}

function parsePublicLoot(value: unknown, index: number): DurablePublicLoot {
  const drop = requiredRecord(value, `public_loot[${index}]`);
  const position = requiredRecord(
    drop.position,
    `public_loot[${index}].position`,
  );
  const actions = requiredRecord(
    drop.actions,
    `public_loot[${index}].actions`,
  );

  return {
    id: text(drop.id, `public_loot[${index}].id`),
    item_instance_id: text(
      drop.item_instance_id,
      `public_loot[${index}].item_instance_id`,
    ),
    item: drop.item === null ? null : parseItem(drop.item),
    zone_key: text(drop.zone_key, `public_loot[${index}].zone_key`),
    zone_instance_key: text(
      drop.zone_instance_key,
      `public_loot[${index}].zone_instance_key`,
    ),
    position: {
      x: integer(position.x, `public_loot[${index}].position.x`),
      y: integer(position.y, `public_loot[${index}].position.y`),
      z: integer(position.z, `public_loot[${index}].position.z`),
    },
    owner_until: nullableText(drop.owner_until),
    expires_at: nullableText(drop.expires_at),
    actions: {
      claim: parseAction(actions.claim),
    },
  };
}

function parseZoneAssignment(value: unknown): DurableZoneAssignment {
  const assignment = requiredRecord(value, "zone_assignment");

  return {
    zone_key: text(assignment.zone_key, "zone_assignment.zone_key"),
    zone_instance_key: text(
      assignment.zone_instance_key,
      "zone_assignment.zone_instance_key",
    ),
    status: text(assignment.status, "zone_assignment.status"),
    fencing_generation: integer(
      assignment.fencing_generation,
      "zone_assignment.fencing_generation",
    ),
    checkpoint: optionalRecord(assignment.checkpoint),
    checkpointed_at: nullableText(assignment.checkpointed_at),
  };
}

function parseAction(value: unknown): GameApiAction {
  const action = requiredRecord(value, "action");
  const method = text(action.method, "action.method");

  if (method !== "POST" && method !== "DELETE") {
    throw new Error(`Unsupported game action method: ${method}`);
  }

  const parsed: GameApiAction = {
    method,
    path: text(action.path, "action.path"),
  };

  if (action.body !== undefined) parsed.body = optionalRecord(action.body);
  assertAction(parsed);
  return parsed;
}

function assertAction(action: GameApiAction): void {
  if (
    !["POST", "DELETE"].includes(action.method) ||
    !action.path.startsWith("/api/game/") ||
    action.path.startsWith("//")
  ) {
    throw new Error("Refusing an invalid game API action");
  }
}

async function responsePayload(response: Response): Promise<unknown> {
  try {
    return await response.json();
  } catch {
    if (response.ok) throw new Error("Game API returned an invalid response");
    return {};
  }
}

function apiError(status: number, payload: unknown): GameApiError {
  const root = optionalRecord(payload);
  const error = optionalRecord(root.error);
  return new GameApiError(
    status,
    typeof error.code === "string" ? error.code : `http_${status}`,
    optionalRecord(error.details),
  );
}

function requiredRecord(
  value: unknown,
  label: string,
): Record<string, unknown> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new Error(`Invalid ${label}`);
  }
  return value as Record<string, unknown>;
}

function optionalRecord(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function array(value: unknown, label: string): unknown[] {
  if (!Array.isArray(value)) throw new Error(`Invalid ${label}`);
  return value;
}

function text(value: unknown, label: string): string {
  if (typeof value !== "string") throw new Error(`Invalid ${label}`);
  return value;
}

function nullableText(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function integer(value: unknown, label: string): number;
function integer(value: unknown): number | null;
function integer(value: unknown, label?: string): number | null {
  if (typeof value === "number" && Number.isSafeInteger(value)) return value;
  if (label) throw new Error(`Invalid ${label}`);
  return null;
}

function nullableInteger(value: unknown): number | null {
  return integer(value);
}

function requiredBoolean(value: unknown, label: string): boolean {
  if (typeof value !== "boolean") throw new Error(`Invalid ${label}`);
  return value;
}
