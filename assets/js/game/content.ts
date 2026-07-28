import type {
  ClassDefinition,
  NpcMarker,
  PartyMember,
  QuestMapArea,
  QuestSummary,
} from "./types";

export const CLASS_DEFINITIONS: ClassDefinition[] = [
  {
    id: "vanguard",
    name: "Vanguard",
    role: "Tank",
    accent: "#d7aa63",
    abilities: [
      {
        id: "shield_bash",
        key: "Q",
        name: "Shield Bash",
        description: "Strike and briefly stagger a nearby foe.",
        icon: "✦",
        cooldown: 5,
        resource: 12,
        targeting: "target",
      },
      {
        id: "challenge",
        key: "W",
        name: "Challenge",
        description: "Force your target to face you.",
        icon: "◆",
        cooldown: 8,
        resource: 20,
        targeting: "target",
      },
      {
        id: "guard",
        key: "E",
        name: "Guard",
        description: "Bolster a nearby ally against incoming harm.",
        icon: "⚑",
        cooldown: 12,
        resource: 28,
        targeting: "ground",
      },
      {
        id: "fortify",
        key: "R",
        name: "Fortify",
        description: "Greatly reduce incoming damage.",
        icon: "⬟",
        cooldown: 30,
        resource: 40,
        targeting: "self",
      },
    ],
  },
  {
    id: "cleric",
    name: "Cleric",
    role: "Healer",
    accent: "#f0dba4",
    abilities: [
      {id: "mend", key: "Q", name: "Mend", description: "Restore an ally.", icon: "✚", cooldown: 2, resource: 18, targeting: "target"},
      {id: "renew", key: "W", name: "Renew", description: "Sustain an ally with restorative light.", icon: "✥", cooldown: 6, resource: 30, targeting: "target"},
      {id: "cleanse", key: "E", name: "Cleanse", description: "Clear a harmful effect from an ally.", icon: "◇", cooldown: 9, resource: 28, targeting: "target"},
      {id: "return_soul", key: "R", name: "Return Soul", description: "Raise a fallen ally.", icon: "☼", cooldown: 60, resource: 65, targeting: "target"},
    ],
  },
  {
    id: "rogue",
    name: "Rogue",
    role: "Melee DPS",
    accent: "#a7c687",
    abilities: [
      {id: "quick_cut", key: "Q", name: "Quick Cut", description: "A fast, economical strike.", icon: "╳", cooldown: 2, resource: 10, targeting: "target"},
      {id: "backstab", key: "W", name: "Backstab", description: "A punishing close-range strike.", icon: "↝", cooldown: 5, resource: 20, targeting: "target"},
      {id: "low_kick", key: "E", name: "Low Kick", description: "Interrupt a nearby foe.", icon: "♢", cooldown: 8, resource: 18, targeting: "target"},
      {id: "vanish", key: "R", name: "Vanish", description: "Drop pressure and evade danger.", icon: "☾", cooldown: 30, resource: 35, targeting: "self"},
    ],
  },
  {
    id: "ranger",
    name: "Ranger",
    role: "Ranged DPS",
    accent: "#8dbb75",
    abilities: [
      {id: "aimed_shot", key: "Q", name: "Aimed Shot", description: "A measured long-range arrow.", icon: "➶", cooldown: 3, resource: 12, targeting: "target"},
      {id: "pinning_arrow", key: "W", name: "Pinning Arrow", description: "Damage and root one foe.", icon: "⌇", cooldown: 8, resource: 25, targeting: "target"},
      {id: "volley", key: "E", name: "Volley", description: "Rain arrows on a nearby area.", icon: "⇊", cooldown: 9, resource: 22, targeting: "ground"},
      {id: "trail_sense", key: "R", name: "Trail Sense", description: "Reveal threats along the trail.", icon: "◎", cooldown: 20, resource: 38, targeting: "self"},
    ],
  },
  {
    id: "wizard",
    name: "Wizard",
    role: "Arcane DPS · Port",
    accent: "#9da8ee",
    abilities: [
      {id: "ember_bolt", key: "Q", name: "Ember Bolt", description: "Hurl focused flame.", icon: "◈", cooldown: 3, resource: 18, targeting: "target"},
      {id: "starfall", key: "W", name: "Starfall", description: "Arcane fire bursts across an area.", icon: "✧", cooldown: 10, resource: 32, targeting: "ground"},
      {id: "frost_bind", key: "E", name: "Frost Bind", description: "Damage and root one foe.", icon: "ϟ", cooldown: 9, resource: 20, targeting: "target"},
      {id: "ley_step", key: "R", name: "Ley Step", description: "Channel a group portal.", icon: "◉", cooldown: 60, resource: 70, targeting: "self"},
    ],
  },
  {
    id: "druid",
    name: "Druid",
    role: "Support · Port",
    accent: "#82c1a1",
    abilities: [
      {id: "wild_mend", key: "Q", name: "Wild Mend", description: "Heal an ally over time.", icon: "❖", cooldown: 4, resource: 15, targeting: "target"},
      {id: "thorn_skin", key: "W", name: "Thorn Skin", description: "Guard an ally with living bark.", icon: "⌁", cooldown: 9, resource: 24, targeting: "target"},
      {id: "grasping_roots", key: "E", name: "Grasping Roots", description: "Damage and root one foe.", icon: "≈", cooldown: 8, resource: 30, targeting: "target"},
      {id: "greenway", key: "R", name: "Greenway", description: "Channel a group passage.", icon: "⌘", cooldown: 60, resource: 70, targeting: "self"},
    ],
  },
  {
    id: "enchanter",
    name: "Enchanter",
    role: "Crowd Control",
    accent: "#c69bd7",
    abilities: [
      {id: "hush", key: "Q", name: "Hush", description: "Reduce a foe's social awareness.", icon: "◌", cooldown: 5, resource: 18, targeting: "target"},
      {id: "mesmeric_veil", key: "W", name: "Mesmeric Veil", description: "Mesmerize one foe until damaged.", icon: "◇", cooldown: 8, resource: 26, targeting: "target"},
      {id: "mind_jolt", key: "E", name: "Mind Jolt", description: "Damage and briefly stagger a foe.", icon: "⌁", cooldown: 7, resource: 22, targeting: "target"},
      {id: "clarity", key: "R", name: "Clarity", description: "Restore an ally's focus or mana.", icon: "✺", cooldown: 20, resource: 55, targeting: "target"},
    ],
  },
];

export const DEMO_PARTY: PartyMember[] = [
  {id: "player", name: "Aldren", className: "Vanguard", kind: "player", level: 4, health: 86, currentHealth: 86, maxHealth: 100, mana: 62, position: {x: -42, z: -72}},
  {id: "cleric", name: "Mara", className: "Cleric", kind: "player", level: 4, health: 100, currentHealth: 100, maxHealth: 100, mana: 78, position: {x: -40, z: -74}},
  {id: "rogue", name: "Vey", className: "Rogue", kind: "player", level: 4, health: 71, currentHealth: 71, maxHealth: 100, mana: 90, position: {x: -45, z: -74}},
  {id: "hireling", name: "Thorn", className: "Ranger", kind: "hireling", level: 4, health: 94, currentHealth: 94, maxHealth: 100, mana: 45, isHireling: true, position: {x: -46, z: -70}},
];

export const DEMO_NPCS: NpcMarker[] = [
  {id: "1001", name: "Ash Gnawer", kind: "npc", level: 2, con: "light-blue", position: {x: 31, z: 48}, health: 82, maxHealth: 100},
  {id: "1003", name: "Thorn Scout", kind: "npc", level: 3, con: "yellow", position: {x: 43, z: 56}, health: 82, maxHealth: 100},
  {id: "1005", name: "Hollow Shaman", kind: "npc", level: 4, con: "red", position: {x: 50, z: 47}, health: 82, maxHealth: 100},
  {id: "1007", name: "Embermaw, the Unforgotten", kind: "npc", level: 7, con: "orange", rare: true, position: {x: 78, z: 82}, health: 100, maxHealth: 100},
];

export const DEMO_QUESTS: QuestSummary[] = [
  {
    id: "road",
    title: "The Lantern Road",
    description: "Follow the guarded road and speak with Warden Elowen.",
    current: 1,
    goal: 1,
    location: "Briarwatch Crossroads",
  },
  {
    id: "camp",
    title: "Teeth in the Thicket",
    description: "Break the Mossfang camp without raising the alarm.",
    current: 2,
    goal: 8,
    location: "Northeast wilderness",
  },
  {
    id: "rare",
    title: "A Root That Walks",
    description: "Find the creature haunting the old stones.",
    current: 0,
    goal: 1,
    location: "The Hushed Ruins",
  },
];

export const QUEST_PRESENTATION: Record<
  string,
  {
    title: string;
    description: string;
    goal: number;
    location: string;
  }
> = {
  first_steps: {
    title: "First Steps into Gloamreach",
    description: "Meet the road warden and learn the way through Lanternwatch.",
    goal: 1,
    location: "South gate of Lanternwatch",
  },
  the_safe_road: {
    title: "The Safe Road",
    description: "Follow the guarded lantern road to the moss bridge.",
    goal: 1,
    location: "Lantern road south",
  },
  beyond_the_lanterns: {
    title: "Spoils Beyond the Lanterns",
    description: "Defeat a wilderness foe and claim one of your personal loot offers.",
    goal: 1,
    location: "Thickets west of the road",
  },
  a_careful_pull: {
    title: "A Careful Pull",
    description: "Break the scout line without calling the whole camp.",
    goal: 4,
    location: "Camp below the ruined watchtower",
  },
  the_unforgotten: {
    title: "The Unforgotten",
    description: "Defeat the rare creature rooted in the old hollow.",
    goal: 1,
    location: "Deep within the Ashen Hollow",
  },
};

export const QUEST_MAP_AREAS: Record<string, QuestMapArea> = {
  first_steps: {
    center: {x: -44, z: -72},
    radius: 12,
    giverInteractionId: "road_warden",
  },
  the_safe_road: {
    center: {x: 5, z: -19.5},
    radius: 14,
  },
  beyond_the_lanterns: {
    center: {x: 5, z: 15},
    radius: 24,
  },
  a_careful_pull: {
    center: {x: 39, z: 54},
    radius: 22,
  },
  the_unforgotten: {
    center: {x: 78, z: 82},
    radius: 18,
  },
};

export const ITEM_PRESENTATION: Record<
  string,
  {name: string; glyph: string; quality: string}
> = {
  starter_satchel: {
    name: "Wayfarer's Satchel",
    glyph: "▦",
    quality: "common",
  },
  field_pack: {name: "Field Pack", glyph: "▦", quality: "common"},
  guarded_blade: {
    name: "Guarded Ironblade",
    glyph: "╱",
    quality: "common",
  },
  mossbound_staff: {
    name: "Mossbound Staff",
    glyph: "ϟ",
    quality: "uncommon",
  },
  rune_woven_cloak: {
    name: "Rune-woven Cloak",
    glyph: "⌁",
    quality: "rare",
  },
  emberheart: {
    name: "Emberheart of the Hollow",
    glyph: "✦",
    quality: "ultra-rare",
  },
};

export const CON_COLORS: Record<string, string> = {
  green: "#63b874",
  "light-blue": "#79c7df",
  blue: "#5b7fe3",
  yellow: "#e6c45b",
  red: "#d75b50",
  purple: "#b57ae2",
  orange: "#ef8a38",
};
