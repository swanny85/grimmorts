import {
  type CSSProperties,
  type FormEvent,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";

import {
  csrfTokenFromPage,
  fetchGameBootstrap,
  GameApiError,
  performGameAction,
  type DurableBagSlot,
  type DurableHireling,
  type DurableInventory,
  type DurableItem,
  type DurableLootOffer,
  type DurablePublicLoot,
  type DurableRecruiter,
  type GameBootstrap,
  type ItemMoveDestination,
  type RecruiterOffering,
} from "./bootstrap";
import {
  CLASS_DEFINITIONS,
  CON_COLORS,
  DEMO_NPCS,
  DEMO_PARTY,
  DEMO_QUESTS,
  ITEM_PRESENTATION,
  QUEST_MAP_AREAS,
  QUEST_PRESENTATION,
} from "./content";
import {serverCentimetresToWorld} from "./coordinates";
import {
  resolveSelectedHireling,
  selectableHirelings,
} from "./hirelings";
import {createStarterZone} from "./scene";
import {GameConnection} from "./socket";
import {
  applyServerMessage,
  emptyWorldState,
  percent,
  rebindNetworkId,
  selectNpcMarkers,
  selectPartyMembers,
  selectPlayer,
  selectTarget,
  type AuthoritativeWorldState,
} from "./state";
import type {
  ConnectionStatus,
  NpcMarker,
  PartyMember,
  QuestMapArea,
  QuestSummary,
  StarterZoneController,
  TargetSummary,
  WorldPoint,
} from "./types";

interface GameClientProps {
  playerName: string;
  token: string;
  classKey: string;
  level: number;
}

interface ChatMessage {
  id: number;
  channel: "system" | "group" | "say";
  author?: string;
  text: string;
}

const EQUIPMENT_SLOT_LABELS: Record<string, string> = {
  head: "Head",
  face: "Face",
  neck: "Neck",
  shoulders: "Shoulders",
  chest: "Chest",
  back: "Back",
  arms: "Arms",
  wrists: "Wrists",
  hands: "Hands",
  waist: "Waist",
  legs: "Legs",
  feet: "Feet",
  primary: "Main Hand",
  secondary: "Off Hand",
  ranged: "Ranged",
  charm: "Charm",
};

const HIRELING_ORDERS = [
  "follow",
  "hold",
  "assist",
  "crowd-control",
  "pull",
  "retreat",
] as const;

type BootstrapStatus = "loading" | "ready" | "demo" | "stale";

function titleizeKey(value: string): string {
  return value
    .split(/[_-]/)
    .filter(Boolean)
    .map(word => `${word.slice(0, 1).toUpperCase()}${word.slice(1)}`)
    .join(" ");
}

function itemPresentation(item: DurableItem): {
  name: string;
  glyph: string;
  quality: string;
} {
  const presentation = ITEM_PRESENTATION[item.template_key];
  const metadataName =
    typeof item.metadata.name === "string" ? item.metadata.name : undefined;
  const metadataRarity =
    typeof item.metadata.rarity === "string"
      ? item.metadata.rarity.replace("_", "-")
      : undefined;

  return {
    name: metadataName ?? presentation?.name ?? titleizeKey(item.template_key),
    glyph: presentation?.glyph ?? "◇",
    quality: metadataRarity ?? presentation?.quality ?? "common",
  };
}

function questSummaries(state: GameBootstrap): QuestSummary[] {
  return state.quests
    .filter(quest => quest.status !== "abandoned")
    .map(quest => {
      const presentation = QUEST_PRESENTATION[quest.quest_key];
      const current =
        objectiveNumber(quest.objectives, "current") ??
        objectiveNumber(quest.objectives, "kills") ??
        (quest.status === "completed" ? presentation?.goal ?? 1 : 0);
      const goal =
        objectiveNumber(quest.objectives, "required") ??
        presentation?.goal ??
        Math.max(current, 1);

      return {
        id: quest.id,
        title: presentation?.title ?? titleizeKey(quest.quest_key),
        description:
          presentation?.description ??
          "Continue this objective in the marked journal area.",
        current: Math.min(current, goal),
        goal,
        location: presentation?.location ?? "Gloamreach",
        status: quest.status,
      };
    });
}

function objectiveNumber(
  objectives: Record<string, unknown>,
  key: string,
): number | null {
  const value = objectives[key];
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0
    ? value
    : null;
}

function durablePartyMembers(
  state: GameBootstrap,
  liveMembers: PartyMember[],
  playerPosition: WorldPoint,
): PartyMember[] {
  const liveByName = new Map(
    liveMembers.map(member => [member.name.toLocaleLowerCase(), member]),
  );
  const members = state.party?.members ?? [
    {character: state.character, role: "leader", joined_at: null},
  ];

  const humans = members.map((member, index) => {
    const live = liveByName.get(member.character.name.toLocaleLowerCase());

    return {
      id: live?.id ?? member.character.id,
      name: member.character.name,
      kind: "player" as const,
      className:
        CLASS_DEFINITIONS.find(
          definition => definition.id === member.character.class_key,
        )?.name ?? titleizeKey(member.character.class_key),
      level: live?.level ?? member.character.level,
      health: live?.health ?? 100,
      currentHealth: live?.currentHealth ?? 100,
      maxHealth: live?.maxHealth ?? 100,
      mana: live?.mana ?? 100,
      position:
        live?.position ?? {
          x: playerPosition.x + index * 1.5,
          z: playerPosition.z + index * 1.5,
        },
    };
  });

  const hirelings = (state.party?.hirelings ?? [])
    .filter(contract => contract.status !== "dismissed")
    .map((contract, index) => {
      const name = contract.name ?? titleizeKey(contract.npc_key);
      const live = liveByName.get(name.toLocaleLowerCase());

      return {
        id: live?.id ?? contract.id,
        name,
        kind: "hireling" as const,
        className:
          CLASS_DEFINITIONS.find(
            definition => definition.id === contract.class_key,
          )?.name ?? titleizeKey(contract.role_key),
        level: live?.level ?? state.character.level,
        health: live?.health ?? (contract.status === "grace" ? 75 : 100),
        currentHealth:
          live?.currentHealth ?? (contract.status === "grace" ? 75 : 100),
        maxHealth: live?.maxHealth ?? 100,
        mana: live?.mana ?? 100,
        isHireling: true,
        position:
          live?.position ?? {
            x: playerPosition.x - (index + 1) * 1.5,
            z: playerPosition.z + (index + 1) * 1.5,
          },
      };
    });

  return [...humans, ...hirelings].slice(0, state.party?.capacity ?? 6);
}

function remainingTime(timestamp: string | null, now: number): string {
  if (!timestamp) return "--:--";
  const milliseconds = Math.max(0, Date.parse(timestamp) - now);
  const seconds = Math.ceil(milliseconds / 1_000);
  const minutes = Math.floor(seconds / 60);
  return `${String(minutes).padStart(2, "0")}:${String(seconds % 60).padStart(2, "0")}`;
}

function gameApiErrorMessage(error: unknown): string {
  if (error instanceof GameApiError) return error.message;
  return error instanceof Error ? error.message : "unknown game API error";
}

function combatEventMessage(payload: unknown): string | null {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return null;
  const event = payload as Record<string, unknown>;

  switch (event.type) {
    case "damage":
      return typeof event.amount === "number"
        ? `${event.amount} damage dealt${event.killed === true ? " · defeated" : ""}.`
        : null;
    case "healing":
      return typeof event.amount === "number"
        ? `${event.amount} health restored.`
        : null;
    case "npc_defeated":
      return `${titleizeKey(
        typeof event.npc_id === "string" ? event.npc_id : "enemy",
      )} defeated.`;
    case "quest_objective":
      return `Quest objective advanced: ${titleizeKey(
        typeof event.target === "string" ? event.target : "objective",
      )}.`;
    case "death":
      return event.entity_kind === "player"
        ? "You have fallen. Your spirit returns to the bind shrine."
        : null;
    case "resurrected":
      return "A fallen ally has been resurrected.";
    case "port_interrupted":
      return "Travel channel interrupted.";
    case "port_completed":
      return "Group travel completed.";
    default:
      return null;
  }
}

function PartyPanel({
  members,
  hireling,
  hirelings,
  recruiter,
  orderReady,
  order,
  orderOpen,
  busyAction,
  onToggleOrders,
  onOrder,
  onRecruit,
  onDismissSelected,
  onSelectHireling,
  onSelectMember,
}: {
  members: PartyMember[];
  hireling: DurableHireling | null;
  hirelings: DurableHireling[];
  recruiter: DurableRecruiter | null;
  orderReady: boolean;
  order: (typeof HIRELING_ORDERS)[number];
  orderOpen: boolean;
  busyAction: string | null;
  onToggleOrders: () => void;
  onOrder: (order: (typeof HIRELING_ORDERS)[number]) => void;
  onRecruit: (offering: RecruiterOffering) => void;
  onDismissSelected: () => void;
  onSelectHireling: (hireling: DurableHireling) => void;
  onSelectMember: (member: PartyMember) => void;
}) {
  const [recruiterOpen, setRecruiterOpen] = useState(false);
  const periodLabel = recruiter
    ? recruiter.billing_period_seconds % 60 === 0
      ? `${recruiter.billing_period_seconds / 60}m`
      : `${recruiter.billing_period_seconds}s`
    : "period";

  return (
    <aside className="game-panel party-panel" aria-label="Party">
      <div className="panel-heading">
        <span>Party</span>
        <span className="panel-count">{members.length}/6</span>
      </div>

      <div className="party-list">
        {members.map(member => (
          <button
            type="button"
            className="party-member"
            key={member.id}
            onClick={() => onSelectMember(member)}
            aria-label={`Target ${member.name}`}
          >
            <div className={`party-sigil sigil-${member.className.toLowerCase()}`}>
              {member.className.slice(0, 1)}
            </div>
            <div className="party-vitals">
              <div className="party-name-row">
                <span>{member.name}</span>
                <span className="party-level">L{member.level}</span>
              </div>
              <div className="vital-track vital-health">
                <span style={{width: `${member.health}%`}} />
              </div>
              <div className="vital-track vital-mana">
                <span style={{width: `${member.mana}%`}} />
              </div>
            </div>
            {member.isHireling ? (
              <span className="hireling-badge" title="Contract hireling">
                AI
              </span>
            ) : null}
          </button>
        ))}
      </div>

      {hirelings.length > 0 ? (
        <div className="hireling-contract-list" aria-label="Hireling contracts">
          {hirelings.map(contract => {
            const contractName =
              contract.name ?? titleizeKey(contract.npc_key);
            const selected = contract.id === hireling?.id;

            return (
              <button
                type="button"
                className="hireling-contract"
                key={contract.id}
                aria-label={`Select ${contractName} for tactics`}
                aria-pressed={selected}
                disabled={busyAction !== null}
                onClick={() => onSelectHireling(contract)}
              >
                <span className="hireling-contract-copy">
                <strong>{contract.name ?? titleizeKey(contract.npc_key)}</strong>
                <span>
                    {titleizeKey(contract.role_key)} · {contract.periodic_fee} coin/{periodLabel}
                    {contract.status === "grace" ? " · Payment grace" : ""}
                </span>
                </span>
                <span className="hireling-contract-selection" aria-hidden="true">
                  {selected ? "Selected" : "Select"}
                </span>
              </button>
            );
          })}
        </div>
      ) : null}

      <div className="hireling-orders">
        <div className="hireling-order-actions">
          <button
            className="orders-trigger"
            type="button"
            onClick={onToggleOrders}
            aria-expanded={orderOpen}
            disabled={!hireling || !orderReady}
          >
            <span>
              {hireling?.name ?? (hireling
                ? titleizeKey(hireling.npc_key)
                : "No hireling")}
            </span>
            <strong>
              {hireling && orderReady
                ? `${titleizeKey(hireling.role_key)} · ${order.replace("-", " ")}`
                : hireling
                  ? "Joining this zone…"
                : "Recruit in town"}
            </strong>
            <span aria-hidden="true">⌄</span>
          </button>
          <button
            className="dismiss-selected"
            type="button"
            disabled={!hireling || busyAction !== null}
            onClick={onDismissSelected}
            aria-label={
              hireling
                ? `Dismiss selected hireling ${hireling.name ?? titleizeKey(hireling.npc_key)}`
                : "Dismiss selected hireling"
            }
          >
            {hireling && busyAction === `dismiss:${hireling.id}`
              ? "Dismissing…"
              : "Dismiss"}
          </button>
        </div>
        {orderOpen && hireling && orderReady ? (
          <div className="orders-menu">
            {HIRELING_ORDERS.map(nextOrder => (
              <button
                key={nextOrder}
                type="button"
                className={nextOrder === order ? "active" : ""}
                onClick={() => onOrder(nextOrder)}
              >
                {nextOrder.replace("-", " ")}
              </button>
            ))}
          </div>
        ) : null}
      </div>

      <div className="recruiter">
        <button
          className="recruiter-trigger"
          type="button"
          aria-expanded={recruiterOpen}
          onClick={() => setRecruiterOpen(current => !current)}
          disabled={!recruiter}
        >
          <span>{recruiter?.name ?? "Recruiter unavailable"}</span>
          <strong>{recruiter?.qualified ? "Hire missing role" : "Return to town"}</strong>
          <span aria-hidden="true">⌄</span>
        </button>

        {recruiterOpen && recruiter ? (
          <div className="recruiter-catalog">
            {!recruiter.qualified ? (
              <p>
                {titleizeKey(
                  recruiter.unavailable_reason ?? "recruiter unavailable",
                )}
              </p>
            ) : null}
            {recruiter.offerings.map(offering => (
              <article key={offering.id}>
                <div>
                  <strong>{offering.name}</strong>
                  <span>{titleizeKey(offering.role_key)}</span>
                  <p>{offering.summary}</p>
                </div>
                <button
                  type="button"
                  disabled={
                    !recruiter.qualified ||
                    members.length >= 6 ||
                    busyAction !== null
                  }
                  onClick={() => onRecruit(offering)}
                >
                  {busyAction === `recruit:${offering.id}`
                    ? "Hiring…"
                    : `${offering.periodic_fee} coin / ${periodLabel}`}
                </button>
              </article>
            ))}
          </div>
        ) : null}
      </div>
    </aside>
  );
}

function QuestPanel({
  quests,
  bootstrapStatus,
}: {
  quests: QuestSummary[];
  bootstrapStatus: BootstrapStatus;
}) {
  return (
    <aside className="game-panel quest-panel" aria-label="Quest journal">
      <div className="panel-heading">
        <span>Wayfinder</span>
        <kbd>J</kbd>
      </div>
      <div className="quest-list">
        {quests.length === 0 ? (
          <article className="quest">
            <div className="quest-title-row">
              <span className="quest-rune">·</span>
              <h3>{bootstrapStatus === "loading" ? "Opening journal…" : "No active quests"}</h3>
            </div>
            <p>Speak with a marked resident in Lanternwatch to begin.</p>
          </article>
        ) : null}
        {quests.map((quest, index) => (
          <article
            className={
              quest.status === "active" ||
              (quest.status === undefined && index === 1)
                ? "quest active"
                : "quest"
            }
            key={quest.id}
          >
            <div className="quest-title-row">
              <span className="quest-rune">
                {quest.status === "completed" ? "✓" : index + 1}
              </span>
              <h3>{quest.title}</h3>
            </div>
            <p>{quest.description}</p>
            <div className="quest-progress-row">
              <span>{quest.location}</span>
              <strong>
                {quest.current}/{quest.goal}
              </strong>
            </div>
            {quest.status === "active" ||
            (quest.status === undefined && index === 1) ? (
              <div className="quest-progress">
                <span style={{width: `${(quest.current / quest.goal) * 100}%`}} />
              </div>
            ) : null}
          </article>
        ))}
      </div>
    </aside>
  );
}

function Minimap({
  position,
  party,
  npcs,
  publicLoot,
  questArea,
  selectedPublicLootId,
  onNpcSelect,
  onPublicLootSelect,
}: {
  position: WorldPoint;
  party: PartyMember[];
  npcs: NpcMarker[];
  publicLoot: DurablePublicLoot[];
  questArea: QuestMapArea | null;
  selectedPublicLootId: string | null;
  onNpcSelect: (id: string) => void;
  onPublicLootSelect: (id: string) => void;
}) {
  const toPercent = (point: WorldPoint): {left: string; top: string} => ({
    left: `${((point.x + 130) / 260) * 100}%`,
    top: `${((point.z + 130) / 260) * 100}%`,
  });

  return (
    <section className="minimap-frame" aria-label="Briarwatch minimap">
      <div className="minimap-compass">N</div>
      <div className="minimap">
        <svg viewBox="0 0 100 100" aria-hidden="true">
          <path
            d="M18 90 C29 78, 35 71, 41 59 S55 40, 67 20"
            fill="none"
            stroke="rgba(194, 169, 113, .34)"
            strokeWidth="5"
            strokeLinecap="round"
          />
          <path
            d="M68 19 C76 15, 82 13, 88 9"
            fill="none"
            stroke="rgba(194, 169, 113, .18)"
            strokeWidth="2"
            strokeLinecap="round"
          />
          <circle cx="18" cy="88" r="8" fill="rgba(211, 177, 109, .1)" />
          <circle cx="82" cy="17" r="7" fill="rgba(116, 164, 139, .08)" />
        </svg>

        {questArea ? (
          <span
            className="quest-map-area"
            style={{
              ...toPercent(questArea.center),
              width: `${(questArea.radius / 130) * 100}%`,
              height: `${(questArea.radius / 130) * 100}%`,
            }}
            title="Broad quest search area"
          />
        ) : null}

        {party.slice(1).map(member => (
          <span
            key={member.id}
            className="map-dot party-dot"
            style={toPercent(member.position)}
            title={member.name}
          />
        ))}

        {npcs.map(npc => {
          const questGiver =
            questArea?.giverInteractionId === npc.interactionId;

          return (
            <button
              key={npc.id}
              type="button"
              className={[
                "map-dot",
                "npc-dot",
                `${npc.kind}-dot`,
                npc.rare ? "rare-dot" : "",
                questGiver ? "quest-giver-dot" : "",
              ].filter(Boolean).join(" ")}
              style={
                {
                  ...toPercent(npc.position),
                  "--dot-color": CON_COLORS[npc.con],
                } as CSSProperties
              }
              aria-label={
                questGiver
                  ? `Quest giver ${npc.name}`
                  : `${npc.kind === "anchor" ? "Select" : "Target"} ${npc.name}`
              }
              title={questGiver ? `Quest giver · ${npc.name}` : npc.name}
              onClick={() => onNpcSelect(npc.id)}
            >
              {questGiver ? <span aria-hidden="true">!</span> : null}
            </button>
          );
        })}

        {publicLoot.map(drop => (
          <button
            key={drop.id}
            type="button"
            className={[
              "map-dot",
              "public-loot-dot",
              selectedPublicLootId === drop.id ? "selected" : "",
            ].filter(Boolean).join(" ")}
            style={toPercent(serverCentimetresToWorld(drop.position))}
            aria-label={`Inspect public loot ${drop.item ? itemPresentation(drop.item).name : drop.id}`}
            title={drop.item ? itemPresentation(drop.item).name : "Public loot"}
            onClick={() => onPublicLootSelect(drop.id)}
          >
            ✦
          </button>
        ))}

        <span
          className="map-dot player-dot"
          style={toPercent(position)}
          title="You"
        >
          <span />
        </span>

        <span
          className="map-landmark shrine-landmark"
          style={toPercent({x: -82, z: -88})}
          title="Briarwatch bind shrine"
        >
          ✦
        </span>
        <span
          className="map-landmark camp-landmark"
          style={toPercent({x: 43, z: 52})}
          title="Mossfang camp"
        >
          ⛺
        </span>
      </div>
      <div className="minimap-caption">
          <span>Gloamreach · Briarwatch</span>
        <span>
          {Math.round(position.x)}, {Math.round(position.z)}
        </span>
      </div>
    </section>
  );
}

function TargetFrame({
  target,
  onInteract,
}: {
  target: TargetSummary | null;
  onInteract: (target: TargetSummary) => void;
}) {
  if (!target) {
    return (
      <div className="target-frame target-empty">
        <span>Select a target</span>
        <small>Choose the world or party panel</small>
      </div>
    );
  }

  return (
    <div
      className={`target-frame ${target.rare ? "target-rare" : ""}`}
      style={{"--con-color": CON_COLORS[target.con]} as CSSProperties}
    >
      {target.rare ? <span className="rare-kicker">Ultra rare</span> : null}
      <div className="target-name-row">
        <span className="target-con" />
        <strong>{target.name}</strong>
        <span>
          {target.friendly ? "Ally · " : ""}
          L{target.level}
        </span>
      </div>
      <div className="target-health">
        <span style={{width: `${target.health}%`}} />
        <em>
          {target.currentHealth} / {target.maxHealth} · {target.health}%
        </em>
      </div>
      <button
        type="button"
        className="target-interact"
        onClick={() => onInteract(target)}
        disabled={!target.interactionId && target.friendly === true}
      >
        <kbd>F</kbd>
        {target.interactionId
          ? target.kind === "corpse"
            ? "Recover / resurrect"
            : "Talk / interact"
          : target.friendly
            ? "Selected ally"
            : "Interact"}
      </button>
    </div>
  );
}

function ChatPanel({
  messages,
  onSend,
}: {
  messages: ChatMessage[];
  onSend: (message: string) => void;
}) {
  const [message, setMessage] = useState("");

  const sendMessage = (): void => {
    const trimmed = message.trim();
    if (!trimmed) return;
    onSend(trimmed);
    setMessage("");
  };

  const submit = (event: FormEvent<HTMLFormElement>): void => {
    event.preventDefault();
    sendMessage();
  };

  return (
    <section className="chat-panel" aria-label="Chat">
      <div className="chat-tabs">
        <button type="button" className="active">General</button>
        <button type="button">Group</button>
        <button type="button">Combat</button>
      </div>
      <div className="chat-log" aria-live="polite">
        {messages.map(entry => (
          <p className={`chat-${entry.channel}`} key={entry.id}>
            <span>
              {entry.channel === "system"
                ? "◆"
                : entry.channel === "group"
                  ? "[Group]"
                  : "[Say]"}
            </span>{" "}
            {entry.author ? <strong>{entry.author}: </strong> : null}
            {entry.text}
          </p>
        ))}
      </div>
      <form className="chat-form" onSubmit={submit}>
        <span aria-hidden="true">›</span>
        <input
          aria-label="Chat message"
          value={message}
          onChange={event => setMessage(event.target.value)}
          onKeyDown={event => {
            if (event.key === "Enter") {
              event.preventDefault();
              sendMessage();
            }
          }}
          placeholder="Chat or /command"
          maxLength={240}
        />
      </form>
    </section>
  );
}

function InventoryPanel({
  playerName,
  className,
  inventory,
  coin,
  bootstrapStatus,
  busyAction,
  destroyConfirmation,
  onClose,
  onDropBag,
  onPrepareDestroyBag,
  onDestroyBag,
  onMoveItem,
  onCancelDestroy,
}: {
  playerName: string;
  className: string;
  inventory: DurableInventory | null;
  coin: number | null;
  bootstrapStatus: BootstrapStatus;
  busyAction: string | null;
  destroyConfirmation: {bagId: string; token: string} | null;
  onClose: () => void;
  onDropBag: (bag: DurableItem) => void;
  onPrepareDestroyBag: (bag: DurableItem) => void;
  onDestroyBag: (bag: DurableItem, confirmation: string) => void;
  onMoveItem: (item: DurableItem, destination: ItemMoveDestination) => void;
  onCancelDestroy: () => void;
}) {
  const [selectedBagIndex, setSelectedBagIndex] = useState(0);
  const [selectedItemId, setSelectedItemId] = useState<string | null>(null);
  const equipment =
    inventory?.equipment ??
    Object.keys(EQUIPMENT_SLOT_LABELS).map(slot => ({slot, item: null}));
  const bagSlots: DurableBagSlot[] =
    inventory?.bags ??
    Array.from({length: 4}, (_, slotIndex) => ({
      slot_index: slotIndex,
      bag: null,
    }));
  const selectedBagSlot =
    bagSlots.find(slot => slot.slot_index === selectedBagIndex) ?? bagSlots[0];
  const selectedBag = selectedBagSlot?.bag ?? null;
  const capacity = selectedBag?.container_capacity ?? 8;
  const contents = selectedBag?.contents ?? [];
  const inventoryItems = [
    ...equipment.flatMap(slot => (slot.item ? [slot.item] : [])),
    ...bagSlots.flatMap(slot => slot.bag?.contents?.map(entry => entry.item) ?? []),
  ];
  const selectedItem =
    inventoryItems.find(item => item.id === selectedItemId) ?? null;
  const confirmation =
    selectedBag && destroyConfirmation?.bagId === selectedBag.id
      ? destroyConfirmation.token
      : null;

  return (
    <section className="inventory-panel game-panel" aria-label="Inventory">
      <div className="inventory-heading">
        <div>
          <span className="eyebrow">Character</span>
          <h2>{playerName} · {className}</h2>
        </div>
        <button
          className="close-button"
          type="button"
          onClick={onClose}
          aria-label="Close inventory"
        >
          ×
        </button>
      </div>

      <div className="inventory-body">
        <div className="equipment-grid">
          {equipment.map(({slot, item}) => {
            const presentation = item ? itemPresentation(item) : null;
            const slotLabel = EQUIPMENT_SLOT_LABELS[slot] ?? titleizeKey(slot);
            return (
              <button
                type="button"
                className={`equipment-slot ${
                  presentation ? `filled ${presentation.quality}` : ""
                } ${item?.id === selectedItemId ? "selected" : ""}`}
                key={slot}
                data-item-id={item?.id}
                disabled={busyAction !== null}
                onClick={() => {
                  if (item) {
                    setSelectedItemId(current => current === item.id ? null : item.id);
                  } else if (selectedItem?.actions.move) {
                    onMoveItem(selectedItem, {
                      location: "equipment",
                      equipment_slot: slot,
                    });
                    setSelectedItemId(null);
                  }
                }}
                title={
                  item
                    ? `${presentation?.name} · ${item.id}`
                    : selectedItem
                      ? `Equip ${itemPresentation(selectedItem).name} in ${slotLabel}`
                      : slotLabel
                }
              >
                <span>{presentation?.glyph ?? "·"}</span>
                <small>{slotLabel}</small>
              </button>
            );
          })}
        </div>

        <div className="bags">
          <div className="bag-heading">
            <div>
              <span className="eyebrow">
                Bag {(selectedBagSlot?.slot_index ?? 0) + 1} of {bagSlots.length}
              </span>
              <h3>
                {selectedBag
                  ? itemPresentation(selectedBag).name
                  : bootstrapStatus === "loading"
                    ? "Loading pack…"
                    : "Empty bag slot"}
              </h3>
            </div>
            <span className="coin">
              <i /> {coin ?? "—"} coin
            </span>
          </div>
          <div className="bag-selector" aria-label="Bag slots">
            {bagSlots.map(slot => (
              <button
                type="button"
                key={slot.slot_index}
                className={slot.slot_index === selectedBagIndex ? "active" : ""}
                data-bag-id={slot.bag?.id}
                onClick={() => {
                  setSelectedBagIndex(slot.slot_index);
                  onCancelDestroy();
                }}
                title={
                  slot.bag
                    ? `${itemPresentation(slot.bag).name} · ${slot.bag.id}`
                    : `Empty bag slot ${slot.slot_index + 1}`
                }
              >
                {slot.bag ? itemPresentation(slot.bag).glyph : "·"}
                <small>{slot.slot_index + 1}</small>
              </button>
            ))}
          </div>
          <div className="bag-grid">
            {Array.from({length: capacity}, (_, index) => {
              const content = contents.find(entry => entry.slot_index === index);
              const item = content?.item;
              const presentation = item ? itemPresentation(item) : null;
              return (
                <button
                  type="button"
                  className={`bag-slot ${presentation?.quality ?? ""} ${
                    item?.id === selectedItemId ? "selected" : ""
                  }`}
                  key={`${selectedBag?.id ?? "empty-bag"}-${index}`}
                  data-item-id={item?.id}
                  disabled={busyAction !== null}
                  onClick={() => {
                    if (item) {
                      setSelectedItemId(current => current === item.id ? null : item.id);
                    } else if (selectedItem?.actions.move && selectedBag) {
                      onMoveItem(selectedItem, {
                        location: "bag_content",
                        container_item_id: selectedBag.id,
                        slot_index: index,
                      });
                      setSelectedItemId(null);
                    }
                  }}
                  title={
                    item
                      ? `${presentation?.name} · ${item.id}`
                      : selectedItem && selectedBag
                        ? `Move ${itemPresentation(selectedItem).name} to slot ${index + 1}`
                        : `Empty slot ${index + 1}`
                  }
                >
                  {presentation ? <span>{presentation.glyph}</span> : null}
                  {presentation ? <small>{presentation.name}</small> : null}
                  {item && item.quantity > 1 ? <b>{item.quantity}</b> : null}
                </button>
              );
            })}
          </div>
          <p className="inventory-move-hint">
            {selectedItem
              ? `${itemPresentation(selectedItem).name} selected — choose an empty equipment or bag slot.`
              : "Select an item, then choose an empty slot to equip, unequip, or move it."}
          </p>
          <div className="bag-actions">
            <button
              type="button"
              disabled={!selectedBag || busyAction !== null}
              onClick={() => selectedBag && onDropBag(selectedBag)}
            >
              {busyAction === `drop:${selectedBag?.id}` ? "Dropping…" : "Drop bag"}
            </button>
            {confirmation && selectedBag ? (
              <button
                className="danger"
                type="button"
                disabled={busyAction !== null}
                onClick={() => onDestroyBag(selectedBag, confirmation)}
              >
                {busyAction === `destroy:${selectedBag.id}`
                  ? "Destroying…"
                  : "Confirm destroy"}
              </button>
            ) : (
              <button
                type="button"
                disabled={!selectedBag || busyAction !== null}
                onClick={() => selectedBag && onPrepareDestroyBag(selectedBag)}
              >
                Destroy bag
              </button>
            )}
          </div>
          {bootstrapStatus === "demo" ? (
            <p className="inventory-offline">
              Durable inventory is unavailable in offline demo mode.
            </p>
          ) : null}
        </div>
      </div>
    </section>
  );
}

function LootOffer({
  offer,
  now,
  busy,
  demo,
  onDecision,
}: {
  offer: DurableLootOffer | null;
  now: number;
  busy: boolean;
  demo: boolean;
  onDecision: (decision: "take" | "leave") => void;
}) {
  const presentation = offer
    ? ITEM_PRESENTATION[offer.template_key] ?? {
        name: titleizeKey(offer.template_key),
        glyph: "✧",
        quality: "common",
      }
    : {name: "Rootglass Charm", glyph: "✧", quality: "uncommon"};

  return (
    <section className="loot-offer game-panel" aria-label="Personal loot">
      <div className="loot-heading">
        <span className="eyebrow">
          {demo ? "Offline spoils preview" : "Personal spoils"}
        </span>
        <span className="loot-timer">
          {offer ? remainingTime(offer.releases_at, now) : "00:54"}
        </span>
      </div>
      <div className="loot-item">
        <div className="loot-icon">{presentation.glyph}</div>
        <div>
          <strong>{presentation.name}</strong>
          <span>{titleizeKey(presentation.quality)} · Personal allocation</span>
          <small>
            {offer ? `From ${titleizeKey(offer.source_key.split(":")[0] ?? "")}` : "+3 Will · +2 Spirit"}
          </small>
        </div>
      </div>
      <p>Leaving this item makes it available to nearby adventurers.</p>
      <div className="loot-actions">
        <button
          type="button"
          disabled={busy}
          onClick={() => onDecision("leave")}
        >
          {busy ? "Working…" : "Leave"}
        </button>
        <button
          className="take"
          type="button"
          disabled={busy}
          onClick={() => onDecision("take")}
        >
          {busy ? "Working…" : "Take"}
        </button>
      </div>
    </section>
  );
}

function PublicLootPanel({
  drops,
  selectedId,
  now,
  busyAction,
  onSelect,
  onClaim,
}: {
  drops: DurablePublicLoot[];
  selectedId: string | null;
  now: number;
  busyAction: string | null;
  onSelect: (id: string) => void;
  onClaim: (drop: DurablePublicLoot) => void;
}) {
  if (drops.length === 0) return null;

  return (
    <section className="public-loot-panel game-panel" aria-label="Public ground loot">
      <div className="panel-heading">
        <span>Public loot</span>
        <span className="panel-count">{drops.length}</span>
      </div>
      <div className="public-loot-list">
        {drops.map(drop => {
          const presentation = drop.item
            ? itemPresentation(drop.item)
            : {name: "Ground container", glyph: "✦", quality: "common"};

          return (
            <article
              className={selectedId === drop.id ? "selected" : ""}
              key={drop.id}
              onClick={() => onSelect(drop.id)}
            >
              <span className={`public-loot-icon ${presentation.quality}`}>
                {presentation.glyph}
              </span>
              <div>
                <strong>{presentation.name}</strong>
                <small>
                  Expires {remainingTime(drop.expires_at, now)}
                </small>
              </div>
              <button
                type="button"
                disabled={busyAction !== null}
                onClick={event => {
                  event.stopPropagation();
                  onClaim(drop);
                }}
              >
                {busyAction === `claim:${drop.id}` ? "Claiming…" : "Claim"}
              </button>
            </article>
          );
        })}
      </div>
    </section>
  );
}

export function GameClient({playerName, token, classKey, level}: GameClientProps) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const controllerRef = useRef<StarterZoneController | null>(null);
  const connectionRef = useRef<GameConnection | null>(null);
  const pendingPositionRef = useRef<WorldPoint | null>(null);
  const pendingNpcsRef = useRef<NpcMarker[] | null>(null);
  const pendingPartyRef = useRef<PartyMember[] | null>(null);
  const bootstrapRef = useRef<GameBootstrap | null>(null);
  const initialWorldRef = useRef<AuthoritativeWorldState>(emptyWorldState());
  const worldRef = useRef<AuthoritativeWorldState>(initialWorldRef.current);
  const messageId = useRef(1);
  const [world, setWorld] = useState<AuthoritativeWorldState>(
    initialWorldRef.current,
  );
  const [position, setPosition] = useState<WorldPoint>({x: -43, z: -74});
  const [demoTarget, setDemoTarget] = useState<TargetSummary | null>(null);
  const [selectedTargetId, setSelectedTargetId] = useState<string | null>(null);
  const [selectedPublicLootId, setSelectedPublicLootId] =
    useState<string | null>(null);
  const [connectionStatus, setConnectionStatus] =
    useState<ConnectionStatus>("connecting");
  const [bootstrap, setBootstrap] = useState<GameBootstrap | null>(null);
  const [bootstrapStatus, setBootstrapStatus] =
    useState<BootstrapStatus>("loading");
  const [busyAction, setBusyAction] = useState<string | null>(null);
  const [destroyConfirmation, setDestroyConfirmation] = useState<{
    bagId: string;
    token: string;
  } | null>(null);
  const [sceneReady, setSceneReady] = useState(false);
  const [hint, setHint] = useState("Right click the road to move");
  const [inventoryOpen, setInventoryOpen] = useState(false);
  const [demoLootVisible, setDemoLootVisible] = useState(true);
  const [orderOpen, setOrderOpen] = useState(false);
  const [selectedHirelingId, setSelectedHirelingId] =
    useState<string | null>(null);
  const [hirelingOrders, setHirelingOrders] =
    useState<Record<string, (typeof HIRELING_ORDERS)[number]>>({});
  const [cooldowns, setCooldowns] = useState([0, 0, 0, 0]);
  const [clock, setClock] = useState(Date.now());
  const [messages, setMessages] = useState<ChatMessage[]>([
    {
      id: 1,
      channel: "system",
      text: "Local client ready. Connecting to the realm…",
    },
  ]);
  const authoritativePlayer = useMemo(() => selectPlayer(world), [world]);
  const activeClassKey =
    authoritativePlayer?.class_id ?? bootstrap?.character.class_key ?? classKey;
  const classDefinition = useMemo(
    () =>
      CLASS_DEFINITIONS.find(definition => definition.id === activeClassKey) ??
      CLASS_DEFINITIONS[0],
    [activeClassKey],
  );
  const abilities = classDefinition?.abilities ?? [];

  const authoritativeParty = useMemo(
    () => selectPartyMembers(world, serverCentimetresToWorld),
    [world],
  );
  const authoritativeNpcs = useMemo(
    () => selectNpcMarkers(world, serverCentimetresToWorld),
    [world],
  );
  const onlineWorldReady =
    connectionStatus === "online" && authoritativePlayer !== null;

  const mapParty = useMemo(
    () => {
      if (onlineWorldReady) return authoritativeParty;
      if (connectionStatus !== "demo") return [];

      return DEMO_PARTY.map(member =>
        member.id === "player"
          ? {
              ...member,
              name: playerName || member.name,
              className: classDefinition?.name ?? member.className,
              level,
              position,
            }
          : member,
      );
    },
    [
      authoritativeParty,
      classDefinition?.name,
      connectionStatus,
      level,
      onlineWorldReady,
      playerName,
      position,
    ],
  );
  const panelParty = useMemo(
    () =>
      bootstrap
        ? durablePartyMembers(bootstrap, authoritativeParty, position)
        : mapParty,
    [authoritativeParty, bootstrap, mapParty, position],
  );
  const activeHirelings = useMemo(
    () => selectableHirelings(bootstrap?.party?.hirelings ?? []),
    [bootstrap?.party?.hirelings],
  );
  const selectedHireling = resolveSelectedHireling(
    activeHirelings,
    selectedHirelingId,
  );
  const hirelingOrder = selectedHireling
    ? hirelingOrders[selectedHireling.id] ?? "follow"
    : "follow";
  const selectedHirelingEntity = selectedHireling
    ? (selectedHireling.entity_id
        ? world.entities.get(selectedHireling.entity_id)
        : undefined) ??
      [...world.entities.values()].find(
        entity =>
          entity.kind === "hireling" &&
          entity.npc_id === selectedHireling.npc_key,
      )
    : undefined;
  const selectedHirelingEntityId =
    selectedHirelingEntity?.kind === "hireling"
      ? String(selectedHirelingEntity.id)
      : null;

  useEffect(() => {
    const resolvedID = selectedHireling?.id ?? null;

    if (resolvedID !== selectedHirelingId) {
      setSelectedHirelingId(resolvedID);
      setOrderOpen(false);
    }
  }, [selectedHireling?.id, selectedHirelingId]);

  const quests =
    bootstrapStatus === "ready" || bootstrapStatus === "stale"
      ? bootstrap
        ? questSummaries(bootstrap)
        : []
      : bootstrapStatus === "demo"
        ? DEMO_QUESTS
        : [];
  const activeQuestKey = bootstrap?.quests.find(
    quest => quest.status === "active",
  )?.quest_key;
  const questArea = activeQuestKey
    ? (QUEST_MAP_AREAS[activeQuestKey] ?? null)
    : null;
  const pendingLoot =
    bootstrap?.pending_loot.find(offer => offer.status === "offered") ?? null;
  const publicLoot = bootstrap?.public_loot ?? [];
  const npcs =
    connectionStatus === "demo" ? DEMO_NPCS : authoritativeNpcs;
  const sceneParty =
    connectionStatus === "demo" ? mapParty : authoritativeParty;
  const target =
    onlineWorldReady
      ? selectTarget(world, selectedTargetId)
      : demoTarget;
  const displayName =
    authoritativePlayer?.name ?? bootstrap?.character.name ?? playerName ?? "Aldren";
  const displayLevel =
    authoritativePlayer?.level ?? bootstrap?.character.level ?? level;
  const playerHealth = authoritativePlayer?.hp ?? 86;
  const playerMaxHealth = authoritativePlayer?.max_hp ?? 100;
  const playerResource = authoritativePlayer?.resource ?? 62;
  const playerMaxResource = authoritativePlayer?.max_resource ?? 100;

  const addMessage = (
    channel: ChatMessage["channel"],
    text: string,
    author?: string,
  ): void => {
    messageId.current += 1;
    setMessages(current => [
      ...current.slice(-18),
      {id: messageId.current, channel, text, author},
    ]);
  };

  const loadBootstrap = useCallback(
    async (
      signal?: AbortSignal,
      announceFailure = true,
    ): Promise<GameBootstrap | null> => {
      try {
        const nextBootstrap = await fetchGameBootstrap(signal);
        bootstrapRef.current = nextBootstrap;
        setBootstrap(nextBootstrap);
        setBootstrapStatus("ready");
        connectionRef.current?.setPartyId(nextBootstrap.party?.id ?? null);
        return nextBootstrap;
      } catch (error) {
        if (signal?.aborted) return null;

        setBootstrapStatus(bootstrapRef.current ? "stale" : "demo");

        if (announceFailure) {
          messageId.current += 1;
          setMessages(current => [
            ...current.slice(-18),
            {
              id: messageId.current,
              channel: "system",
              text: bootstrapRef.current
                ? "Durable state refresh failed; showing the last known inventory."
                : "Durable state is unavailable; inventory and loot are in offline demo mode.",
            },
          ]);
        }

        console.error("Could not load durable game state.", error);
        return null;
      }
    },
    [],
  );

  useEffect(() => {
    const controller = new AbortController();
    setBootstrapStatus(bootstrapRef.current ? "stale" : "loading");
    void loadBootstrap(controller.signal);
    return () => controller.abort();
  }, [loadBootstrap, token]);

  useEffect(() => {
    connectionRef.current?.setPartyId(bootstrap?.party?.id ?? null);
  }, [bootstrap?.party?.id]);

  useEffect(() => {
    if (
      selectedPublicLootId &&
      !publicLoot.some(drop => drop.id === selectedPublicLootId)
    ) {
      setSelectedPublicLootId(null);
    }
  }, [publicLoot, selectedPublicLootId]);

  useEffect(() => {
    pendingNpcsRef.current = npcs;
    controllerRef.current?.syncNpcs(npcs);
  }, [npcs]);

  useEffect(() => {
    pendingPartyRef.current = sceneParty;
    controllerRef.current?.syncParty(sceneParty);
  }, [sceneParty]);

  useEffect(() => {
    if (connectionStatus !== "online") return undefined;

    const interval = window.setInterval(() => {
      void loadBootstrap(undefined, false);
    }, 10_000);

    return () => window.clearInterval(interval);
  }, [connectionStatus, loadBootstrap]);

  useEffect(() => {
    const interval = window.setInterval(() => setClock(Date.now()), 250);
    return () => window.clearInterval(interval);
  }, []);

  useEffect(() => {
    const handleInventoryKey = (event: KeyboardEvent): void => {
      if (
        event.key.toLowerCase() === "i" &&
        !(event.target instanceof HTMLInputElement) &&
        !(event.target instanceof HTMLTextAreaElement)
      ) {
        setInventoryOpen(current => !current);
      }
    };
    window.addEventListener("keydown", handleInventoryKey);
    return () => window.removeEventListener("keydown", handleInventoryKey);
  }, []);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return undefined;
    let disposed = false;

    const connection = new GameConnection(
      token,
      {name: playerName, classId: classKey, level},
      setConnectionStatus,
      (event, payload) => {
        if (event === "ZoneTransfer") {
          const transfer = payload as {
            status?: string;
            network_id?: number;
          };

          if (
            transfer.status === "recovered" &&
            typeof transfer.network_id === "number"
          ) {
            const reboundWorld = rebindNetworkId(
              worldRef.current,
              transfer.network_id,
            );
            worldRef.current = reboundWorld;
            setWorld(reboundWorld);
          }
        }

        if (
          event === "JoinSnapshot" ||
          event === "StateDelta" ||
          event === "FullSnapshot"
        ) {
          const nextWorld = applyServerMessage(
            worldRef.current,
            event,
            payload,
          );
          worldRef.current = nextWorld;
          setWorld(nextWorld);

          const playerEntity = selectPlayer(nextWorld);

          if (playerEntity) {
            const authoritativePosition = serverCentimetresToWorld(playerEntity);
            setPosition(authoritativePosition);
            pendingPositionRef.current = authoritativePosition;
            controllerRef.current?.reconcile(authoritativePosition);
          }

          const liveNpcs = selectNpcMarkers(
            nextWorld,
            serverCentimetresToWorld,
          );
          pendingNpcsRef.current = liveNpcs;
          controllerRef.current?.syncNpcs(liveNpcs);

          const liveParty = selectPartyMembers(
            nextWorld,
            serverCentimetresToWorld,
          );
          pendingPartyRef.current = liveParty;
          controllerRef.current?.syncParty(liveParty);

          if (event === "JoinSnapshot") {
            void loadBootstrap(undefined, false);
          }
        }

        if (event === "CombatEvent") {
          const eventPayload = payload as {type?: string};
          const message = combatEventMessage(payload);
          if (message) addMessage("system", message);

          if (
            eventPayload.type === "npc_defeated" ||
            eventPayload.type === "quest_objective"
          ) {
            void loadBootstrap(undefined, false);
          }
        }

        if (event === "LootOffer" || event === "GroupUpdate") {
          void loadBootstrap(undefined, false);
        }

        if (event === "GroupUpdate") {
          const update = payload as {
            status?: string;
            inviter?: string;
          };

          if (update.status === "invite_received") {
            addMessage(
              "system",
              `${update.inviter ?? "A player"} invited you. Type /accept or /decline.`,
            );
          } else if (update.status === "grace") {
            addMessage(
              "system",
              "A hireling contract could not be paid. The party has 60 seconds before dismissal.",
            );
          } else if (update.status === "dismissed") {
            addMessage("system", "A hireling contract ended.");
          }
        }

        if (event === "CommandResult") {
          const result = payload as {accepted?: boolean; reason?: string};
          if (result.accepted === false || result.reason) {
            addMessage("system", `Command rejected: ${result.reason ?? "unknown"}.`);
          }
        }

        if (event === "ProtocolError") {
          addMessage("system", "The realm sent an unreadable state frame.");
        }

        if (event === "SessionReplaced") {
          addMessage(
            "system",
            "This character was opened in another gameplay session.",
          );
        }

        if (event === "DemoReady") {
          addMessage(
            "system",
            "Offline demo preview active. Commands and inventory changes are local only.",
          );
        }

        if (event === "ChatMessage") {
          const message = payload as {
            body?: string;
            channel?: "group" | "say" | "tell";
            from?: string;
          };

          if (message.body) {
            addMessage(
              message.channel === "group" ? "group" : "say",
              message.body,
              message.from,
            );
          }
        }

        if (event === "ChatResult") {
          const result = payload as {
            system?: string;
            command?: string;
            status?: string;
            to?: string;
          };
          const summary =
            result.system ??
            [
              result.command ? `/${result.command}` : undefined,
              result.status,
              result.to ? `to ${result.to}` : undefined,
            ]
              .filter(Boolean)
              .join(" ");

          if (summary) addMessage("system", summary);

          if (
            result.command &&
            ["accept", "decline", "leave", "kick", "promote", "invite"].includes(
              result.command,
            )
          ) {
            void loadBootstrap(undefined, false);
          }
        }

        if (event === "ChatError") {
          const result = payload as {reason?: string};
          addMessage(
            "system",
            `Chat command failed: ${(result.reason ?? "unknown").replaceAll("_", " ")}.`,
          );
        }
      },
    );
    connectionRef.current = connection;
    connection.connect();

    void createStarterZone(
      canvas,
      {
        onMove: setPosition,
        onTarget: nextTarget => {
          setDemoTarget(nextTarget);
          setSelectedTargetId(nextTarget?.id ?? null);
        },
        onAbility: abilityIndex => {
          const ability = abilities[abilityIndex];
          if (!ability) return;
          setCooldowns(current =>
            current.map((readyAt, index) =>
              index === abilityIndex ? Date.now() + ability.cooldown * 1_000 : readyAt,
            ),
          );
        },
        onCommand: command => connection.send(command),
        onHint: nextHint => {
          setHint(nextHint);
          window.setTimeout(
            () => setHint("Right click to move · Shift-drag to pan"),
            1_900,
          );
        },
      },
      classKey,
    ).then(controller => {
      if (disposed) {
        controller.dispose();
        return;
      }
      controllerRef.current = controller;
      if (pendingPositionRef.current) {
        controller.reconcile(pendingPositionRef.current);
        pendingPositionRef.current = null;
      }
      if (pendingNpcsRef.current) {
        controller.syncNpcs(pendingNpcsRef.current);
        pendingNpcsRef.current = null;
      }
      if (pendingPartyRef.current) {
        controller.syncParty(pendingPartyRef.current);
        pendingPartyRef.current = null;
      }
      setSceneReady(true);
    });

    return () => {
      disposed = true;
      controllerRef.current?.dispose();
      controllerRef.current = null;
      pendingPositionRef.current = null;
      pendingNpcsRef.current = null;
      pendingPartyRef.current = null;
      worldRef.current = emptyWorldState();
      connection.setPartyId(null);
      connection.destroy();
      connectionRef.current = null;
    };
  }, [token, playerName, classKey, level, loadBootstrap]);

  const castAbility = (index: number): void => {
    if ((cooldowns[index] ?? 0) > Date.now()) return;
    controllerRef.current?.castAbility(index);
  };

  const sendChat = (message: string): void => {
    connectionRef.current?.sendChat(message);

    if (connectionStatus === "online") return;

    if (message === "/help") {
      addMessage(
        "system",
        "/invite, /accept, /decline, /leave, /kick, /promote, /group, /say, /tell, /reply",
      );
      return;
    }

    if (message.startsWith("/group ")) {
      addMessage("group", message.slice(7), playerName);
      return;
    }

    if (message.startsWith("/invite ")) {
      addMessage("system", `Invitation sent to ${message.slice(8)}.`);
      return;
    }

    addMessage("say", message.replace(/^\/say\s+/, ""), playerName);
  };

  const chooseHirelingOrder = (
    order: (typeof HIRELING_ORDERS)[number],
  ): void => {
    if (!selectedHireling || !selectedHirelingEntityId) {
      addMessage(
        "system",
        "That hireling is not materialized in the current zone yet.",
      );
      return;
    }

    setHirelingOrders(current => ({
      ...current,
      [selectedHireling.id]: order,
    }));
    setOrderOpen(false);
    connectionRef.current?.send({
      type: "HirelingOrder",
      hireling_id: selectedHirelingEntityId,
      order,
    });
    addMessage(
      "group",
      `Order acknowledged: ${order.replace("-", " ")}.`,
      selectedHireling.name ?? titleizeKey(selectedHireling.npc_key),
    );
  };

  const decideLoot = async (decision: "take" | "leave"): Promise<void> => {
    if (pendingLoot) {
      const csrfToken = csrfTokenFromPage();

      if (!csrfToken) {
        addMessage("system", "The page security token is missing; reload before looting.");
        return;
      }

      const action = pendingLoot.actions[decision];
      setBusyAction(`loot:${pendingLoot.id}`);

      try {
        await performGameAction(action, csrfToken);
        await loadBootstrap(undefined, false);
        addMessage(
          "system",
          decision === "take"
            ? `${titleizeKey(pendingLoot.template_key)} added to your inventory.`
            : `${titleizeKey(pendingLoot.template_key)} is now public loot.`,
        );
      } catch (error) {
        addMessage("system", `Loot failed: ${gameApiErrorMessage(error)}.`);
        await loadBootstrap(undefined, false);
      } finally {
        setBusyAction(null);
      }

      return;
    }

    connectionRef.current?.send({
      type: "LootDecision",
      loot_id: "demo-rootglass",
      decision,
    });
    setDemoLootVisible(false);
    addMessage(
      "system",
      decision === "take"
        ? "Rootglass Charm added to Wayfarer's Pack."
        : "Rootglass Charm is now public loot.",
    );
  };

  const dropBag = async (bag: DurableItem): Promise<void> => {
    const action = bag.actions.drop;
    const csrfToken = csrfTokenFromPage();

    if (!action || !csrfToken) {
      addMessage(
        "system",
        action
          ? "The page security token is missing; reload before dropping a bag."
          : "This bag cannot be dropped.",
      );
      return;
    }

    setBusyAction(`drop:${bag.id}`);

    try {
      await performGameAction(action, csrfToken);
      setDestroyConfirmation(null);
      await loadBootstrap(undefined, false);
      addMessage(
        "system",
        `${itemPresentation(bag).name} dropped. Owner lock: 00:30.`,
      );
    } catch (error) {
      addMessage("system", `Bag drop failed: ${gameApiErrorMessage(error)}.`);
      await loadBootstrap(undefined, false);
    } finally {
      setBusyAction(null);
    }
  };

  const prepareDestroyBag = async (bag: DurableItem): Promise<void> => {
    const action = bag.actions.destroy;
    const csrfToken = csrfTokenFromPage();

    if (!action || !csrfToken) {
      addMessage(
        "system",
        action
          ? "The page security token is missing; reload before destroying a bag."
          : "This bag cannot be destroyed.",
      );
      return;
    }

    setBusyAction(`confirm-destroy:${bag.id}`);

    try {
      await performGameAction(action, csrfToken);
      await loadBootstrap(undefined, false);
      addMessage("system", `${itemPresentation(bag).name} destroyed.`);
    } catch (error) {
      if (
        error instanceof GameApiError &&
        error.code === "confirmation_required" &&
        typeof error.details.confirmation === "string"
      ) {
        setDestroyConfirmation({
          bagId: bag.id,
          token: error.details.confirmation,
        });
      } else {
        addMessage(
          "system",
          `Could not prepare bag destruction: ${gameApiErrorMessage(error)}.`,
        );
      }
    } finally {
      setBusyAction(null);
    }
  };

  const destroyBag = async (
    bag: DurableItem,
    confirmation: string,
  ): Promise<void> => {
    const action = bag.actions.destroy;
    const csrfToken = csrfTokenFromPage();

    if (!action || !csrfToken) {
      addMessage("system", "Reload before confirming bag destruction.");
      return;
    }

    setBusyAction(`destroy:${bag.id}`);

    try {
      await performGameAction(action, csrfToken, {confirmation});
      setDestroyConfirmation(null);
      await loadBootstrap(undefined, false);
      addMessage(
        "system",
        `${itemPresentation(bag).name} and its contents were destroyed.`,
      );
    } catch (error) {
      setDestroyConfirmation(null);
      addMessage("system", `Bag destruction failed: ${gameApiErrorMessage(error)}.`);
      await loadBootstrap(undefined, false);
    } finally {
      setBusyAction(null);
    }
  };

  const moveItem = async (
    item: DurableItem,
    destination: ItemMoveDestination,
  ): Promise<void> => {
    const action = item.actions.move;
    const csrfToken = csrfTokenFromPage();

    if (!action || !csrfToken) {
      addMessage("system", "Reload before moving this item.");
      return;
    }

    setBusyAction(`move:${item.id}`);

    try {
      await performGameAction(action, csrfToken, {destination});
      await loadBootstrap(undefined, false);
      addMessage("system", `${itemPresentation(item).name} moved.`);
    } catch (error) {
      addMessage("system", `Item move failed: ${gameApiErrorMessage(error)}.`);
      await loadBootstrap(undefined, false);
    } finally {
      setBusyAction(null);
    }
  };

  const recruitHireling = async (
    offering: RecruiterOffering,
  ): Promise<void> => {
    const csrfToken = csrfTokenFromPage();

    if (!csrfToken) {
      addMessage("system", "Reload before recruiting a hireling.");
      return;
    }

    setBusyAction(`recruit:${offering.id}`);

    try {
      await performGameAction(offering.action, csrfToken);
      await loadBootstrap(undefined, false);
      addMessage(
        "system",
        `${offering.name} joined the party for ${offering.periodic_fee} coin per contract period.`,
      );
    } catch (error) {
      addMessage("system", `Recruitment failed: ${gameApiErrorMessage(error)}.`);
      await loadBootstrap(undefined, false);
    } finally {
      setBusyAction(null);
    }
  };

  const dismissHireling = async (
    hireling: DurableHireling,
  ): Promise<void> => {
    const csrfToken = csrfTokenFromPage();

    if (!csrfToken) {
      addMessage("system", "Reload before dismissing a hireling.");
      return;
    }

    setBusyAction(`dismiss:${hireling.id}`);

    try {
      await performGameAction(hireling.actions.dismiss, csrfToken);
      await loadBootstrap(undefined, false);
      setSelectedHirelingId(current =>
        current === hireling.id ? null : current,
      );
      setHirelingOrders(current => {
        const next = {...current};
        delete next[hireling.id];
        return next;
      });
      addMessage(
        "system",
        `${hireling.name ?? titleizeKey(hireling.npc_key)} was dismissed.`,
      );
    } catch (error) {
      addMessage("system", `Dismissal failed: ${gameApiErrorMessage(error)}.`);
      await loadBootstrap(undefined, false);
    } finally {
      setBusyAction(null);
    }
  };

  const claimPublicLoot = async (drop: DurablePublicLoot): Promise<void> => {
    const csrfToken = csrfTokenFromPage();

    if (!csrfToken) {
      addMessage("system", "Reload before claiming public loot.");
      return;
    }

    setBusyAction(`claim:${drop.id}`);

    try {
      await performGameAction(drop.actions.claim, csrfToken);
      setSelectedPublicLootId(null);
      await loadBootstrap(undefined, false);
      addMessage(
        "system",
        `${drop.item ? itemPresentation(drop.item).name : "Ground container"} claimed.`,
      );
    } catch (error) {
      addMessage("system", `Public loot claim failed: ${gameApiErrorMessage(error)}.`);
      await loadBootstrap(undefined, false);
    } finally {
      setBusyAction(null);
    }
  };

  return (
    <div className="game-client">
      <canvas
        id="grimmorts-world"
        ref={canvasRef}
        className="game-canvas"
        aria-label="Grimmorts game world"
      />
      <div className="game-vignette" />
      <div className="game-noise" />

      {!sceneReady ? (
        <div className="world-loading" role="status">
          <span className="loading-rune">G</span>
          <strong>Entering Briarwatch Vale</strong>
          <small>Binding waystone paths…</small>
        </div>
      ) : null}

      <header className="game-topbar">
        <div className="realm-mark">
          <span className="realm-rune">G</span>
          <div>
            <strong>Grimmorts</strong>
            <span>Verdant Reach · Realm I</span>
          </div>
        </div>
        <div className="zone-heading">
          <span className="zone-kicker">The Lantern Road</span>
          <strong>Gloamreach</strong>
          <span>Duskhour · 18:42</span>
        </div>
        <div className={`connection-state state-${connectionStatus}`}>
          <span />
          {bootstrapStatus === "demo" || connectionStatus === "demo"
            ? "Offline demo"
            : bootstrapStatus === "stale"
              ? "Realm online · state stale"
              : connectionStatus === "online"
                ? "Realm online"
                : "Joining realm"}
        </div>
      </header>

      <PartyPanel
        members={panelParty}
        hireling={selectedHireling}
        hirelings={activeHirelings}
        recruiter={bootstrap?.recruiter ?? null}
        orderReady={selectedHirelingEntityId !== null}
        order={hirelingOrder}
        orderOpen={orderOpen}
        busyAction={busyAction}
        onToggleOrders={() => setOrderOpen(current => !current)}
        onOrder={chooseHirelingOrder}
        onRecruit={offering => void recruitHireling(offering)}
        onDismissSelected={() =>
          selectedHireling && void dismissHireling(selectedHireling)
        }
        onSelectHireling={hireling => {
          setSelectedHirelingId(hireling.id);
          setOrderOpen(false);
        }}
        onSelectMember={member =>
          controllerRef.current?.selectPartyMember(member.id)
        }
      />
      <QuestPanel quests={quests} bootstrapStatus={bootstrapStatus} />

      <Minimap
        position={position}
        party={mapParty}
        npcs={npcs}
        publicLoot={publicLoot}
        questArea={questArea}
        selectedPublicLootId={selectedPublicLootId}
        onNpcSelect={id => {
          setSelectedTargetId(id);
          controllerRef.current?.selectNpc(id);
        }}
        onPublicLootSelect={setSelectedPublicLootId}
      />

      <div className="target-anchor">
        <TargetFrame
          target={target}
          onInteract={selected => {
            connectionRef.current?.send({
              type: "Interact",
              entity_id: selected.id,
            });
            setHint(`Interacting with ${selected.name}`);
          }}
        />
      </div>

      <div className="world-hint" aria-live="polite">{hint}</div>

      <ChatPanel messages={messages} onSend={sendChat} />

      <div className="player-hud">
        <div className="player-orb">
          <span>{displayName.slice(0, 1).toUpperCase()}</span>
          <em>{displayLevel}</em>
        </div>
        <div className="player-bars">
          <div className="player-name">
            <strong>{displayName}</strong>
            <span>{classDefinition?.name ?? "Vanguard"}</span>
          </div>
          <div className="large-vital health">
            <span style={{width: `${percent(playerHealth, playerMaxHealth)}%`}} />
            <em>{playerHealth} / {playerMaxHealth}</em>
          </div>
          <div className="large-vital mana">
            <span style={{width: `${percent(playerResource, playerMaxResource)}%`}} />
            <em>{playerResource} / {playerMaxResource}</em>
          </div>
          <div className="experience-track">
            <span style={{width: "68%"}} />
          </div>
        </div>
      </div>

      <nav className="action-bar" aria-label="Abilities">
        {abilities.map((ability, index) => {
          const remaining = Math.max(0, (cooldowns[index] ?? 0) - clock);
          return (
            <button
              key={ability.key}
              className={remaining > 0 ? "ability cooling" : "ability"}
              type="button"
              onClick={() => castAbility(index)}
              disabled={remaining > 0}
              title={`${ability.name} — ${ability.description}`}
              style={{"--ability-accent": classDefinition?.accent} as CSSProperties}
            >
              <kbd>{ability.key}</kbd>
              <span>{ability.icon}</span>
              <small>{ability.name}</small>
              <i>{ability.resource}</i>
              {remaining > 0 ? (
                <b>{Math.max(1, Math.ceil(remaining / 1_000))}</b>
              ) : null}
            </button>
          );
        })}
        <button
          type="button"
          className="utility-action"
          title="Recenter camera (Y)"
          onClick={() => controllerRef.current?.recenter()}
        >
          <kbd>Y</kbd>
          <span>⌾</span>
          <small>Recenter</small>
        </button>
        <button
          type="button"
          className="utility-action"
          title="Open inventory (I)"
          onClick={() => setInventoryOpen(current => !current)}
        >
          <kbd>I</kbd>
          <span>▦</span>
          <small>Inventory</small>
        </button>
      </nav>

      {pendingLoot || (bootstrapStatus === "demo" && demoLootVisible) ? (
        <LootOffer
          offer={pendingLoot}
          now={clock}
          busy={busyAction === `loot:${pendingLoot?.id}`}
          demo={!pendingLoot}
          onDecision={decision => void decideLoot(decision)}
        />
      ) : null}

      <PublicLootPanel
        drops={publicLoot}
        selectedId={selectedPublicLootId}
        now={clock}
        busyAction={busyAction}
        onSelect={setSelectedPublicLootId}
        onClaim={drop => void claimPublicLoot(drop)}
      />

      {inventoryOpen ? (
        <InventoryPanel
          playerName={displayName}
          className={classDefinition?.name ?? "Vanguard"}
          inventory={bootstrap?.inventory ?? null}
          coin={bootstrap?.character.coin ?? null}
          bootstrapStatus={bootstrapStatus}
          busyAction={busyAction}
          destroyConfirmation={destroyConfirmation}
          onClose={() => setInventoryOpen(false)}
          onDropBag={bag => void dropBag(bag)}
          onPrepareDestroyBag={bag => void prepareDestroyBag(bag)}
          onDestroyBag={(bag, confirmation) =>
            void destroyBag(bag, confirmation)
          }
          onMoveItem={(item, destination) =>
            void moveItem(item, destination)
          }
          onCancelDestroy={() => setDestroyConfirmation(null)}
        />
      ) : null}

      <div className="control-legend">
        <span><kbd>RMB</kbd> Move / context</span>
        <span><kbd>F</kbd> Interact</span>
        <span><kbd>Shift</kbd> + drag Pan</span>
        <span><kbd>Wheel</kbd> Zoom</span>
      </div>
    </div>
  );
}
