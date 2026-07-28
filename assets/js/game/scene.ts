import {
  AbstractEngine,
  ArcRotateCamera,
  Color3,
  Color4,
  DirectionalLight,
  Engine,
  GlowLayer,
  HemisphericLight,
  Mesh,
  MeshBuilder,
  PointLight,
  Scene,
  StandardMaterial,
  TransformNode,
  Vector3,
  WebGPUEngine,
} from "@babylonjs/core";

import {
  CLASS_DEFINITIONS,
  CON_COLORS,
} from "./content";
import type {
  NpcMarker,
  PartyMember,
  SceneCallbacks,
  StarterZoneController,
  TargetSummary,
  WorldPoint,
} from "./types";

interface NpcVisual {
  definition: NpcMarker;
  root: TransformNode;
  ring: Mesh;
  conRing: Mesh;
  healthFill: Mesh;
  targetPosition: Vector3;
  baseY: number;
  phase: number;
}

interface TouchPoint {
  x: number;
  y: number;
  startedX: number;
  startedY: number;
  startedAt: number;
}

interface PartyVisual {
  id: string;
  definition: PartyMember;
  root: TransformNode;
  ring: Mesh;
  targetPosition: Vector3;
}

const PLAYER_START = new Vector3(-43, 1.4, -74);
const WORLD_LIMIT = 122;
const WALK_SPEED = 0.6;

const clamp = (value: number, minimum: number, maximum: number): number =>
  Math.min(maximum, Math.max(minimum, value));

const quantize = (value: number): number => Math.round(value * 100) / 100;

function makeMaterial(
  scene: Scene,
  name: string,
  color: string,
  options: {emissive?: string; alpha?: number} = {},
): StandardMaterial {
  const material = new StandardMaterial(name, scene);
  material.diffuseColor = Color3.FromHexString(color);
  material.specularColor = Color3.FromHexString("#11150f");

  if (options.emissive) {
    material.emissiveColor = Color3.FromHexString(options.emissive);
  }

  if (options.alpha !== undefined) {
    material.alpha = options.alpha;
    material.transparencyMode = StandardMaterial.MATERIAL_ALPHABLEND;
  }

  return material;
}

async function createEngine(canvas: HTMLCanvasElement): Promise<AbstractEngine> {
  const webGpuAvailable =
    "gpu" in navigator && (await WebGPUEngine.IsSupportedAsync);

  if (webGpuAvailable) {
    try {
      const webGpuEngine = new WebGPUEngine(canvas, {
        antialias: true,
        adaptToDeviceRatio: true,
      });
      await webGpuEngine.initAsync();
      return webGpuEngine;
    } catch (error) {
      console.info("WebGPU unavailable; using WebGL 2.", error);
    }
  }

  return new Engine(
    canvas,
    true,
    {
      adaptToDeviceRatio: true,
      antialias: true,
      preserveDrawingBuffer: false,
      stencil: true,
      useHighPrecisionFloats: false,
    },
    false,
  );
}

function createRoadSegment(
  scene: Scene,
  from: WorldPoint,
  to: WorldPoint,
  width: number,
  material: StandardMaterial,
): Mesh {
  const dx = to.x - from.x;
  const dz = to.z - from.z;
  const length = Math.hypot(dx, dz);
  const road = MeshBuilder.CreateBox(
    `road-${from.x}-${from.z}`,
    {width, height: 0.09, depth: length},
    scene,
  );
  road.position.set((from.x + to.x) / 2, 0.08, (from.z + to.z) / 2);
  road.rotation.y = Math.atan2(dx, dz);
  road.material = material;
  road.metadata = {walkable: true};
  return road;
}

function createHouse(
  scene: Scene,
  position: Vector3,
  scale: number,
  wallMaterial: StandardMaterial,
  roofMaterial: StandardMaterial,
): void {
  const house = MeshBuilder.CreateBox(
    "timber-house",
    {width: 6.6 * scale, height: 3.5 * scale, depth: 5.4 * scale},
    scene,
  );
  house.position = position.add(new Vector3(0, 1.75 * scale, 0));
  house.material = wallMaterial;

  const roof = MeshBuilder.CreateCylinder(
    "steep-roof",
    {
      height: 4.8 * scale,
      diameterTop: 0,
      diameterBottom: 8.7 * scale,
      tessellation: 4,
    },
    scene,
  );
  roof.position = position.add(new Vector3(0, 5 * scale, 0));
  roof.rotation.y = Math.PI / 4;
  roof.material = roofMaterial;

  const door = MeshBuilder.CreateBox(
    "oak-door",
    {width: 1.25 * scale, height: 2.3 * scale, depth: 0.18 * scale},
    scene,
  );
  door.position = position.add(
    new Vector3(0, 1.2 * scale, -2.77 * scale),
  );
  door.material = makeMaterial(scene, "oak", "#3a271b");
}

function createTown(
  scene: Scene,
  materials: Record<string, StandardMaterial>,
): void {
  const houses = [
    {x: -63, z: -83, scale: 1.05},
    {x: -48, z: -95, scale: 0.9},
    {x: -30, z: -90, scale: 1.12},
    {x: -19, z: -72, scale: 0.82},
    {x: -61, z: -60, scale: 0.88},
  ];

  for (const house of houses) {
    createHouse(
      scene,
      new Vector3(house.x, 0, house.z),
      house.scale,
      materials.plaster,
      materials.roof,
    );
  }

  const tower = MeshBuilder.CreateCylinder(
    "watch-tower",
    {height: 11, diameter: 7, tessellation: 8},
    scene,
  );
  tower.position.set(-10, 5.5, -55);
  tower.material = materials.stone;

  const towerRoof = MeshBuilder.CreateCylinder(
    "watch-tower-roof",
    {height: 4, diameterTop: 0, diameterBottom: 9.5, tessellation: 8},
    scene,
  );
  towerRoof.position.set(-10, 13, -55);
  towerRoof.material = materials.roof;

  for (let index = 0; index < 10; index += 1) {
    const lantern = MeshBuilder.CreateSphere(
      "road-lantern",
      {diameter: 0.45, segments: 6},
      scene,
    );
    lantern.position.set(-35 + index * 7.5, 2.1, -62 + index * 7.8);
    lantern.material = materials.lantern;

    const post = MeshBuilder.CreateCylinder(
      "lantern-post",
      {height: 3.5, diameter: 0.18, tessellation: 6},
      scene,
    );
    post.position = lantern.position.add(new Vector3(0, -1.7, 0));
    post.material = materials.wood;
  }
}

function createShrine(
  scene: Scene,
  materials: Record<string, StandardMaterial>,
): void {
  for (let ring = 0; ring < 3; ring += 1) {
    const step = MeshBuilder.CreateCylinder(
      "bind-shrine-step",
      {
        height: 0.35,
        diameter: 10 - ring * 2.2,
        tessellation: 12,
      },
      scene,
    );
    step.position.set(-82, 0.18 + ring * 0.32, -88);
    step.material = materials.stone;
  }

  const crystal = MeshBuilder.CreatePolyhedron(
    "waystone-crystal",
    {type: 1, size: 2.8},
    scene,
  );
  crystal.position.set(-82, 4.25, -88);
  crystal.scaling.y = 1.8;
  crystal.material = materials.crystal;

  const shrineLight = new PointLight(
    "shrine-light",
    new Vector3(-82, 5, -88),
    scene,
  );
  shrineLight.diffuse = Color3.FromHexString("#75d9c7");
  shrineLight.intensity = 7;
  shrineLight.range = 24;
}

function createCamp(
  scene: Scene,
  materials: Record<string, StandardMaterial>,
): void {
  const campCenter = new Vector3(43, 0, 52);

  for (const offset of [
    new Vector3(-9, 0, -3),
    new Vector3(7, 0, -8),
    new Vector3(10, 0, 7),
  ]) {
    const tent = MeshBuilder.CreateCylinder(
      "mossfang-tent",
      {
        height: 7,
        diameter: 5.6,
        tessellation: 3,
      },
      scene,
    );
    tent.rotation.z = Math.PI / 2;
    tent.rotation.y = Math.atan2(offset.x, offset.z);
    tent.position = campCenter.add(offset).add(new Vector3(0, 2.1, 0));
    tent.scaling.y = 0.72;
    tent.material = materials.tent;
  }

  const fire = MeshBuilder.CreateCylinder(
    "campfire",
    {height: 0.8, diameterTop: 0.35, diameterBottom: 1.3, tessellation: 7},
    scene,
  );
  fire.position = campCenter.add(new Vector3(0, 0.45, 0));
  fire.material = materials.fire;

  const fireLight = new PointLight(
    "campfire-light",
    campCenter.add(new Vector3(0, 2.7, 0)),
    scene,
  );
  fireLight.diffuse = Color3.FromHexString("#e98b43");
  fireLight.intensity = 5;
  fireLight.range = 19;

  for (let index = 0; index < 9; index += 1) {
    const stake = MeshBuilder.CreateCylinder(
      "camp-stake",
      {height: 2.8, diameterTop: 0.05, diameterBottom: 0.32, tessellation: 5},
      scene,
    );
    const angle = (index / 9) * Math.PI * 2;
    stake.position.set(
      campCenter.x + Math.cos(angle) * 15,
      1.35,
      campCenter.z + Math.sin(angle) * 13,
    );
    stake.rotation.z = index % 2 === 0 ? 0.08 : -0.08;
    stake.material = materials.wood;
  }
}

function createRuins(
  scene: Scene,
  materials: Record<string, StandardMaterial>,
): void {
  const center = new Vector3(79, 0, 82);

  for (let index = 0; index < 7; index += 1) {
    const angle = (index / 7) * Math.PI * 2;
    const height = 3.8 + (index % 3) * 1.4;
    const pillar = MeshBuilder.CreateCylinder(
      "ruined-pillar",
      {height, diameter: 1.8, tessellation: 7},
      scene,
    );
    pillar.position.set(
      center.x + Math.cos(angle) * 10,
      height / 2,
      center.z + Math.sin(angle) * 8,
    );
    pillar.rotation.z = index % 2 === 0 ? 0.06 : -0.08;
    pillar.material = materials.ruin;
  }

  const dais = MeshBuilder.CreateCylinder(
    "ruined-dais",
    {height: 0.45, diameter: 16, tessellation: 10},
    scene,
  );
  dais.position = center.add(new Vector3(0, 0.18, 0));
  dais.material = materials.ruin;
}

function createForest(
  scene: Scene,
  materials: Record<string, StandardMaterial>,
): void {
  const trunkSource = MeshBuilder.CreateCylinder(
    "tree-trunk-source",
    {height: 4.5, diameterTop: 0.45, diameterBottom: 0.85, tessellation: 6},
    scene,
  );
  trunkSource.material = materials.wood;
  trunkSource.setEnabled(false);

  const crownSource = MeshBuilder.CreateCylinder(
    "tree-crown-source",
    {height: 6.8, diameterTop: 0.4, diameterBottom: 5.2, tessellation: 7},
    scene,
  );
  crownSource.material = materials.pine;
  crownSource.setEnabled(false);

  let seed = 1_987_331;
  const random = (): number => {
    seed = (seed * 48_271) % 2_147_483_647;
    return seed / 2_147_483_647;
  };

  for (let index = 0; index < 112; index += 1) {
    const x = random() * 232 - 116;
    const z = random() * 232 - 116;
    const nearTown = x > -95 && x < -5 && z > -112 && z < -42;
    const nearCamp = x > 22 && x < 63 && z > 32 && z < 70;
    const nearRuins = x > 62 && x < 98 && z > 66 && z < 100;
    const nearRoad = Math.abs(z - x - -30) < 10 && x > -45 && x < 40;

    if (nearTown || nearCamp || nearRuins || nearRoad) continue;

    const size = 0.72 + random() * 0.75;
    const trunk = trunkSource.createInstance(`tree-trunk-${index}`);
    trunk.position.set(x, 2.2 * size, z);
    trunk.scaling.set(size, size, size);
    trunk.rotation.y = random() * Math.PI;

    const crown = crownSource.createInstance(`tree-crown-${index}`);
    crown.position.set(x, 6.1 * size, z);
    crown.scaling.set(size, size, size);
    crown.rotation.y = random() * Math.PI;
  }

  for (let index = 0; index < 34; index += 1) {
    const rock = MeshBuilder.CreatePolyhedron(
      "field-rock",
      {type: 1, size: 0.8 + random() * 1.6},
      scene,
    );
    rock.position.set(random() * 230 - 115, 0.55, random() * 230 - 115);
    rock.scaling.y = 0.5 + random() * 0.5;
    rock.rotation.set(random(), random() * Math.PI, random());
    rock.material = materials.rock;
  }
}

function createHumanoid(
  scene: Scene,
  name: string,
  position: Vector3,
  armorMaterial: StandardMaterial,
  skinMaterial: StandardMaterial,
): TransformNode {
  const root = new TransformNode(name, scene);
  root.position = position.clone();

  const body = MeshBuilder.CreateCapsule(
    `${name}-body`,
    {height: 2.8, radius: 0.68, tessellation: 8},
    scene,
  );
  body.parent = root;
  body.position.y = 1.2;
  body.material = armorMaterial;

  const head = MeshBuilder.CreateSphere(
    `${name}-head`,
    {diameter: 1.05, segments: 8},
    scene,
  );
  head.parent = root;
  head.position.y = 3;
  head.material = skinMaterial;

  const cloak = MeshBuilder.CreateCylinder(
    `${name}-cloak`,
    {height: 2.7, diameterTop: 0.65, diameterBottom: 1.55, tessellation: 7},
    scene,
  );
  cloak.parent = root;
  cloak.position.set(0, 1.25, 0.48);
  cloak.material = armorMaterial;

  return root;
}

function createPlayerAndParty(
  scene: Scene,
  materials: Record<string, StandardMaterial>,
): TransformNode {
  const player = createHumanoid(
    scene,
    "player",
    PLAYER_START,
    materials.player,
    materials.skin,
  );

  const shield = MeshBuilder.CreateCylinder(
    "player-shield",
    {height: 0.28, diameter: 1.75, tessellation: 8},
    scene,
  );
  shield.parent = player;
  shield.position.set(-0.86, 1.25, -0.05);
  shield.rotation.z = Math.PI / 2;
  shield.material = materials.gold;

  return player;
}

function createPartyVisual(
  scene: Scene,
  member: PartyMember,
  materials: Record<string, StandardMaterial>,
): PartyVisual {
  const materialKey = member.className.toLowerCase();
  const root = createHumanoid(
    scene,
    `party-${member.id}`,
    new Vector3(member.position.x, 1.4, member.position.z),
    materials[materialKey] ?? materials.player,
    materials.skin,
  );
  root.scaling.setAll(member.isHireling ? 0.94 : 0.98);

  for (const mesh of root.getChildMeshes()) {
    mesh.metadata = {partyId: member.id};
  }

  const ring = MeshBuilder.CreateTorus(
    `party-${member.id}-selection`,
    {diameter: 2.7, thickness: 0.12, tessellation: 36},
    scene,
  );
  ring.parent = root;
  ring.position.y = -1.25;
  ring.material = materials.selection;
  ring.isVisible = false;

  return {
    id: member.id,
    definition: member,
    root,
    ring,
    targetPosition: root.position.clone(),
  };
}

function createNpc(
  scene: Scene,
  npc: NpcMarker,
  materials: Record<string, StandardMaterial>,
  index: number,
): NpcVisual {
  const root = new TransformNode(`npc-${npc.id}`, scene);
  root.position.set(npc.position.x, npc.rare ? 1.35 : 1, npc.position.z);
  root.metadata = {npcId: npc.id};

  const body = MeshBuilder.CreateCapsule(
    `${npc.id}-body`,
    {
      height: npc.rare ? 4.6 : 2.7,
      radius: npc.rare ? 1.15 : 0.72,
      tessellation: 7,
    },
    scene,
  );
  body.parent = root;
  body.position.y = npc.rare ? 1.4 : 0.85;
  body.material = npc.rare ? materials.rare : materials.goblin;
  body.metadata = {npcId: npc.id};

  const head = MeshBuilder.CreateSphere(
    `${npc.id}-head`,
    {diameter: npc.rare ? 1.65 : 1.1, segments: 7},
    scene,
  );
  head.parent = root;
  head.position.y = npc.rare ? 4 : 2.45;
  head.material = npc.rare ? materials.rare : materials.goblin;
  head.metadata = {npcId: npc.id};

  const earLeft = MeshBuilder.CreateCylinder(
    `${npc.id}-ear`,
    {
      height: npc.rare ? 1.35 : 0.75,
      diameterTop: 0,
      diameterBottom: npc.rare ? 0.75 : 0.45,
      tessellation: 5,
    },
    scene,
  );
  earLeft.parent = root;
  earLeft.position.set(npc.rare ? -1.1 : -0.7, npc.rare ? 4.1 : 2.5, 0);
  earLeft.rotation.z = -Math.PI / 2;
  earLeft.material = body.material;
  earLeft.metadata = {npcId: npc.id};

  const earRight = earLeft.clone(`${npc.id}-ear-right`, root);
  if (earRight) {
    earRight.position.x *= -1;
    earRight.rotation.z *= -1;
    earRight.metadata = {npcId: npc.id};
  }

  const ring = MeshBuilder.CreateTorus(
    `${npc.id}-selection`,
    {
      diameter: npc.rare ? 4.1 : 2.7,
      thickness: 0.12,
      tessellation: 36,
    },
    scene,
  );
  ring.parent = root;
  ring.position.y = npc.rare ? -1.25 : -0.92;
  ring.material = materials.selection;
  ring.isVisible = false;

  const conRing = MeshBuilder.CreateTorus(
    `${npc.id}-con`,
    {
      diameter: npc.rare ? 3.6 : 2.25,
      thickness: npc.rare ? 0.11 : 0.075,
      tessellation: 32,
    },
    scene,
  );
  conRing.parent = root;
  conRing.position.y = npc.rare ? -1.22 : -0.9;
  conRing.material = materials[`con-${npc.con}`] ?? materials["con-yellow"];
  conRing.visibility = npc.rare ? 0.9 : 0.65;

  const healthBack = MeshBuilder.CreateBox(
    `${npc.id}-health-back`,
    {width: npc.rare ? 3.6 : 2.35, height: 0.24, depth: 0.08},
    scene,
  );
  healthBack.parent = root;
  healthBack.position.set(0, npc.rare ? 5.25 : 3.35, 0);
  healthBack.material = materials.healthBack;
  healthBack.billboardMode = Mesh.BILLBOARDMODE_ALL;

  const healthFill = MeshBuilder.CreateBox(
    `${npc.id}-health-fill`,
    {width: npc.rare ? 3.42 : 2.2, height: 0.14, depth: 0.1},
    scene,
  );
  healthFill.parent = root;
  healthFill.position.set(0, npc.rare ? 5.25 : 3.35, -0.05);
  healthFill.material = materials.health;
  healthFill.billboardMode = Mesh.BILLBOARDMODE_ALL;

  const visual = {
    definition: npc,
    root,
    ring,
    conRing,
    healthFill,
    targetPosition: root.position.clone(),
    baseY: root.position.y,
    phase: index * 1.7,
  };

  updateNpcVisual(visual, npc, materials);
  return visual;
}

function createAbilityPulse(
  scene: Scene,
  position: Vector3,
  material: StandardMaterial,
): void {
  const pulse = MeshBuilder.CreateTorus(
    "ability-pulse",
    {diameter: 2, thickness: 0.13, tessellation: 48},
    scene,
  );
  pulse.position = new Vector3(position.x, 0.25, position.z);
  pulse.material = material;
  const started = performance.now();

  const observer = scene.onBeforeRenderObservable.add(() => {
    const progress = (performance.now() - started) / 650;
    pulse.scaling.setAll(1 + progress * 4);
    pulse.visibility = 1 - progress;

    if (progress >= 1) {
      scene.onBeforeRenderObservable.remove(observer);
      pulse.dispose();
    }
  });
}

function toTarget(npc: NpcMarker): TargetSummary {
  const maximum = Math.max(npc.maxHealth, 1);
  const current = Math.max(npc.health, 0);

  return {
    id: npc.id,
    name: npc.name,
    kind: npc.kind,
    level: npc.level,
    con: npc.con,
    health: Math.round(Math.min(100, (current / maximum) * 100)),
    currentHealth: current,
    maxHealth: maximum,
    rare: npc.rare,
    friendly: false,
    ...(npc.interactionId ? {interactionId: npc.interactionId} : {}),
  };
}

function partyTarget(member: PartyMember): TargetSummary {
  return {
    id: member.id,
    name: member.name,
    kind: member.kind,
    level: member.level,
    con: "yellow",
    health: member.health,
    currentHealth: member.currentHealth,
    maxHealth: member.maxHealth,
    friendly: true,
  };
}

function updateNpcVisual(
  visual: NpcVisual,
  definition: NpcMarker,
  materials: Record<string, StandardMaterial>,
): void {
  visual.definition = definition;
  visual.targetPosition.set(
    definition.position.x,
    definition.rare ? 1.35 : 1,
    definition.position.z,
  );
  visual.baseY = visual.targetPosition.y;
  visual.root.setEnabled(!definition.dead);
  visual.conRing.material =
    materials[`con-${definition.con}`] ?? materials["con-yellow"];

  const health = Math.min(
    1,
    Math.max(0, definition.health / Math.max(definition.maxHealth, 1)),
  );
  visual.healthFill.scaling.x = Math.max(health, 0.001);
  const width = definition.rare ? 3.42 : 2.2;
  visual.healthFill.position.x = -((1 - health) * width) / 2;
}

export async function createStarterZone(
  canvas: HTMLCanvasElement,
  callbacks: SceneCallbacks,
  classKey = "vanguard",
): Promise<StarterZoneController> {
  const engine = await createEngine(canvas);
  const scene = new Scene(engine);
  scene.clearColor = new Color4(0.035, 0.055, 0.047, 1);
  scene.fogMode = Scene.FOGMODE_EXP2;
  scene.fogDensity = 0.007;
  scene.fogColor = Color3.FromHexString("#17241e");
  scene.imageProcessingConfiguration.contrast = 1.18;
  scene.imageProcessingConfiguration.exposure = 1.05;

  const materials = {
    ground: makeMaterial(scene, "forest-floor", "#263729"),
    road: makeMaterial(scene, "lantern-road", "#665c49"),
    plaster: makeMaterial(scene, "old-plaster", "#716a52"),
    roof: makeMaterial(scene, "weathered-roof", "#302b28"),
    stone: makeMaterial(scene, "town-stone", "#686b60"),
    ruin: makeMaterial(scene, "ruin-stone", "#4e554b"),
    rock: makeMaterial(scene, "field-rock-material", "#3f4b41"),
    wood: makeMaterial(scene, "dark-wood", "#3a2a20"),
    pine: makeMaterial(scene, "pine-boughs", "#1a3a2b"),
    tent: makeMaterial(scene, "mossfang-hide", "#465641"),
    fire: makeMaterial(scene, "ember", "#d66b32", {emissive: "#ff7e32"}),
    lantern: makeMaterial(scene, "lantern", "#e3ad58", {emissive: "#d78a32"}),
    crystal: makeMaterial(scene, "waystone", "#63bcae", {emissive: "#3c9b8e", alpha: 0.92}),
    player: makeMaterial(scene, "vanguard-armor", "#435568"),
    cleric: makeMaterial(scene, "cleric-cloth", "#c3b48b"),
    rogue: makeMaterial(scene, "rogue-leather", "#506048"),
    ranger: makeMaterial(scene, "ranger-cloak", "#4f735a"),
    skin: makeMaterial(scene, "skin", "#b88968"),
    gold: makeMaterial(scene, "old-gold", "#b28b4c", {emissive: "#241807"}),
    goblin: makeMaterial(scene, "mossfang-skin", "#638059"),
    rare: makeMaterial(scene, "root-bound", "#7b4d2d", {emissive: "#3e1608"}),
    selection: makeMaterial(scene, "selection-ring", "#e5bd6d", {emissive: "#d79538"}),
    ability: makeMaterial(scene, "ability-pulse", "#79c9c1", {emissive: "#4ba89f", alpha: 0.86}),
    healthBack: makeMaterial(scene, "npc-health-back", "#151714", {alpha: 0.88}),
    health: makeMaterial(scene, "npc-health", "#a84438", {emissive: "#32100c"}),
    "con-green": makeMaterial(scene, "con-green", CON_COLORS.green, {emissive: "#17381e"}),
    "con-light-blue": makeMaterial(scene, "con-light-blue", CON_COLORS["light-blue"], {emissive: "#173642"}),
    "con-blue": makeMaterial(scene, "con-blue", CON_COLORS.blue, {emissive: "#172650"}),
    "con-yellow": makeMaterial(scene, "con-yellow", CON_COLORS.yellow, {emissive: "#3f3516"}),
    "con-red": makeMaterial(scene, "con-red", CON_COLORS.red, {emissive: "#481713"}),
    "con-purple": makeMaterial(scene, "con-purple", CON_COLORS.purple, {emissive: "#321742"}),
    "con-orange": makeMaterial(scene, "con-orange", CON_COLORS.orange, {emissive: "#4a220c"}),
  };

  const ground = MeshBuilder.CreateGround(
    "walkable-ground",
    {width: 260, height: 260, subdivisions: 2},
    scene,
  );
  ground.material = materials.ground;
  ground.metadata = {walkable: true};

  const roadPoints: WorldPoint[] = [
    {x: -72, z: -94},
    {x: -45, z: -73},
    {x: -18, z: -49},
    {x: 5, z: -20},
    {x: 22, z: 10},
    {x: 34, z: 38},
    {x: 43, z: 51},
  ];

  for (let index = 0; index < roadPoints.length - 1; index += 1) {
    const from = roadPoints[index];
    const to = roadPoints[index + 1];
    if (from && to) createRoadSegment(scene, from, to, 7.5, materials.road);
  }

  createTown(scene, materials);
  createShrine(scene, materials);
  createCamp(scene, materials);
  createRuins(scene, materials);
  createForest(scene, materials);

  const player = createPlayerAndParty(scene, materials);
  const partyVisuals: PartyVisual[] = [];
  const partyById = new Map(partyVisuals.map(visual => [visual.id, visual]));
  const npcVisuals: NpcVisual[] = [];
  const npcById = new Map(npcVisuals.map(npc => [npc.definition.id, npc]));

  const hemiLight = new HemisphericLight(
    "forest-ambient",
    new Vector3(0.25, 1, -0.4),
    scene,
  );
  hemiLight.diffuse = Color3.FromHexString("#9bb7aa");
  hemiLight.groundColor = Color3.FromHexString("#131b17");
  hemiLight.intensity = 1.65;

  const moonLight = new DirectionalLight(
    "late-sun",
    new Vector3(-0.5, -1, 0.35),
    scene,
  );
  moonLight.position.set(50, 80, -40);
  moonLight.diffuse = Color3.FromHexString("#d6cda8");
  moonLight.intensity = 2.1;

  const glow = new GlowLayer("world-glow", scene, {
    blurKernelSize: 48,
    mainTextureSamples: 2,
  });
  glow.intensity = 0.42;

  const camera = new ArcRotateCamera(
    "locked-tactical-camera",
    -Math.PI / 2.45,
    0.93,
    42,
    PLAYER_START,
    scene,
  );
  camera.fov = 0.72;
  camera.minZ = 0.2;
  camera.maxZ = 420;
  camera.lowerRadiusLimit = 27;
  camera.upperRadiusLimit = 58;
  camera.inputs.clear();

  let selectedNpc: NpcVisual | null = null;
  let selectedNpcId: string | null = null;
  let selectedPartyId: string | null = null;
  let partyDefinitions = new Map<string, PartyMember>();
  let pendingGroundAbility: number | null = null;
  let destination: Vector3 | null = null;
  let reconciliationOffset = Vector3.Zero();
  const abilityReadyAt = [0, 0, 0, 0];
  const classDefinition =
    CLASS_DEFINITIONS.find(definition => definition.id === classKey) ??
    CLASS_DEFINITIONS[0];
  let panOffset = Vector3.Zero();
  let lastMovePublished = 0;
  let lastHintAt = 0;
  let pointerX = canvas.clientWidth / 2;
  let pointerY = canvas.clientHeight / 2;
  let mousePanning = false;
  let lastMousePoint = {x: 0, y: 0};
  const touchPoints = new Map<number, TouchPoint>();
  let lastTouchDistance = 0;
  let lastTouchMidpoint = {x: 0, y: 0};

  const publishMove = (): void => {
    callbacks.onMove({
      x: quantize(player.position.x),
      z: quantize(player.position.z),
    });
  };

  const selectNpc = (id: string): void => {
    const nextNpc = npcById.get(id) ?? null;

    for (const member of partyVisuals) {
      member.ring.isVisible = false;
    }

    selectedPartyId = null;

    for (const npc of npcVisuals) {
      npc.ring.isVisible = npc === nextNpc;
    }

    selectedNpc = nextNpc;
    selectedNpcId = id;

    if (nextNpc) {
      callbacks.onTarget(toTarget(nextNpc.definition));
    }

    callbacks.onCommand({type: "SelectTarget", entity_id: id});
  };

  const selectPartyMember = (id: string): void => {
    const member = partyDefinitions.get(id) ?? null;

    for (const npc of npcVisuals) {
      npc.ring.isVisible = false;
    }

    selectedNpc = null;
    selectedNpcId = null;
    selectedPartyId = member?.id ?? null;

    for (const visual of partyVisuals) {
      visual.ring.isVisible = visual.id === selectedPartyId;
    }

    callbacks.onTarget(member ? partyTarget(member) : null);

    if (member) {
      callbacks.onCommand({type: "SelectTarget", entity_id: member.id});
    }
  };

  const syncNpcs = (npcs: NpcMarker[]): void => {
    const incomingIds = new Set(npcs.map(npc => npc.id));

    for (let index = npcVisuals.length - 1; index >= 0; index -= 1) {
      const visual = npcVisuals[index];
      if (!visual || incomingIds.has(visual.definition.id)) continue;

      if (selectedNpcId === visual.definition.id) {
        selectedNpc = null;
        selectedNpcId = null;
        callbacks.onTarget(null);
      }

      npcById.delete(visual.definition.id);
      visual.root.dispose(false);
      npcVisuals.splice(index, 1);
    }

    if (selectedNpcId && !incomingIds.has(selectedNpcId)) {
      selectedNpc = null;
      selectedNpcId = null;
      callbacks.onTarget(null);
    }

    for (const npc of npcs) {
      const existing = npcById.get(npc.id);

      if (existing) {
        updateNpcVisual(existing, npc, materials);
      } else {
        const visual = createNpc(scene, npc, materials, npcVisuals.length);
        npcVisuals.push(visual);
        npcById.set(npc.id, visual);
      }
    }

    if (selectedNpcId) {
      selectedNpc = npcById.get(selectedNpcId) ?? null;

      for (const visual of npcVisuals) {
        visual.ring.isVisible = visual === selectedNpc;
      }

      if (selectedNpc) {
        callbacks.onTarget(toTarget(selectedNpc.definition));
      }
    }
  };

  const syncParty = (members: PartyMember[]): void => {
    partyDefinitions = new Map(members.map(member => [member.id, member]));
    const companions = members.slice(1);
    const incomingIds = new Set(companions.map(member => member.id));

    for (let index = partyVisuals.length - 1; index >= 0; index -= 1) {
      const visual = partyVisuals[index];
      if (!visual || incomingIds.has(visual.id)) continue;

      if (selectedPartyId === visual.id) {
        selectedPartyId = null;
        callbacks.onTarget(null);
      }

      partyById.delete(visual.id);
      visual.root.dispose(false);
      partyVisuals.splice(index, 1);
    }

    for (const member of companions) {
      const existing = partyById.get(member.id);
      const target = new Vector3(member.position.x, 1.4, member.position.z);

      if (existing) {
        existing.definition = member;
        existing.targetPosition.copyFrom(target);
      } else {
        const visual = createPartyVisual(scene, member, materials);
        partyVisuals.push(visual);
        partyById.set(member.id, visual);
      }
    }

    if (selectedPartyId) {
      const selectedMember = partyDefinitions.get(selectedPartyId);

      if (selectedMember) {
        callbacks.onTarget(partyTarget(selectedMember));
      } else {
        selectedPartyId = null;
        callbacks.onTarget(null);
      }
    }
  };

  const performAbility = (
    index: number,
    position: Vector3,
    targetId?: string,
  ): void => {
    const ability = classDefinition?.abilities[index];
    if (!ability) return;

    createAbilityPulse(scene, position, materials.ability);
    abilityReadyAt[index] = performance.now() + ability.cooldown * 1_000;
    callbacks.onAbility(index);
    callbacks.onHint(ability.name);
    callbacks.onCommand({
      type: "CastAbility",
      ability: ability.id,
      ...(targetId ? {target_id: targetId} : {}),
      x: quantize(position.x),
      z: quantize(position.z),
    });
  };

  const pickAt = (
    clientX: number,
    clientY: number,
    moveOnGround: boolean,
    contextualAttack: boolean,
  ): void => {
    const rect = canvas.getBoundingClientRect();
    const renderX = ((clientX - rect.left) / rect.width) * engine.getRenderWidth();
    const renderY = ((clientY - rect.top) / rect.height) * engine.getRenderHeight();
    const pick = scene.pick(
      renderX,
      renderY,
      mesh =>
        Boolean(
          mesh.metadata?.walkable ||
            mesh.metadata?.npcId ||
            mesh.metadata?.partyId,
        ),
    );

    if (!pick?.hit || !pick.pickedMesh) return;

    if (pendingGroundAbility !== null && pick.pickedPoint) {
      const aimedPosition = new Vector3(
        clamp(pick.pickedPoint.x, -WORLD_LIMIT, WORLD_LIMIT),
        player.position.y,
        clamp(pick.pickedPoint.z, -WORLD_LIMIT, WORLD_LIMIT),
      );
      const abilityIndex = pendingGroundAbility;
      pendingGroundAbility = null;
      performAbility(abilityIndex, aimedPosition);
      return;
    }

    const partyId = pick.pickedMesh.metadata?.partyId as string | undefined;
    if (partyId) {
      selectPartyMember(partyId);
      return;
    }

    const npcId = pick.pickedMesh.metadata?.npcId as string | undefined;
    if (npcId) {
      selectNpc(npcId);
      if (contextualAttack) {
        const npc = npcById.get(npcId)?.definition;

        if (npc?.interactionId) {
          callbacks.onCommand({type: "Interact", entity_id: npcId});
          callbacks.onHint(`Interacting with ${npc.name}`);
        } else {
          callbacks.onCommand({type: "BasicAttack", entity_id: npcId});
          callbacks.onHint(`Engaging ${npc?.name ?? "target"}`);
        }
      }
      return;
    }

    if (moveOnGround && pick.pickedPoint) {
      destination = new Vector3(
        clamp(pick.pickedPoint.x, -WORLD_LIMIT, WORLD_LIMIT),
        player.position.y,
        clamp(pick.pickedPoint.z, -WORLD_LIMIT, WORLD_LIMIT),
      );
      panOffset.scaleInPlace(0.45);
      callbacks.onCommand({
        type: "MoveTo",
        x: quantize(destination.x),
        z: quantize(destination.z),
      });
    }
  };

  const castAbility = (index: number): void => {
    const ability = classDefinition?.abilities[index];
    if (!ability) return;

    if ((abilityReadyAt[index] ?? 0) > performance.now()) {
      return;
    }

    if (ability.targeting === "ground") {
      pendingGroundAbility = index;
      callbacks.onHint(`Aim ${ability.name}, then click or tap the ground`);
      return;
    }

    const selectedTargetId =
      selectedNpcId ?? selectedPartyId ?? undefined;

    if (ability.targeting === "target" && !selectedTargetId) {
      const now = performance.now();
      if (now - lastHintAt > 750) {
        callbacks.onHint(`${ability.name} needs a target`);
        lastHintAt = now;
      }
      return;
    }

    const pulsePosition =
      ability.targeting === "target" && selectedNpc
        ? selectedNpc.root.position
        : ability.targeting === "target" && selectedPartyId
          ? partyById.get(selectedPartyId)?.root.position ?? player.position
        : player.position;

    performAbility(index, pulsePosition, selectedTargetId);
  };

  const handleKeyDown = (event: KeyboardEvent): void => {
    if (
      event.target instanceof HTMLInputElement ||
      event.target instanceof HTMLTextAreaElement
    ) {
      return;
    }

    const key = event.key.toLowerCase();

    if (key === "escape" && pendingGroundAbility !== null) {
      pendingGroundAbility = null;
      callbacks.onHint("Ability targeting cancelled");
      return;
    }

    if (["q", "w", "e", "r"].includes(key)) {
      event.preventDefault();
      castAbility(["q", "w", "e", "r"].indexOf(key));
    }

    if (key === " " || key === "y") {
      event.preventDefault();
      panOffset = Vector3.Zero();
    }

    if (key === "s") {
      destination = null;
      callbacks.onCommand({type: "Stop"});
    }

    if (key === "f" && selectedNpc) {
      event.preventDefault();
      callbacks.onCommand({
        type: "Interact",
        entity_id: selectedNpc.definition.id,
      });
      callbacks.onHint(`Interacting with ${selectedNpc.definition.name}`);
    }
  };

  const handleContextMenu = (event: MouseEvent): void => event.preventDefault();

  const handleWheel = (event: WheelEvent): void => {
    event.preventDefault();
    camera.radius = clamp(camera.radius + event.deltaY * 0.025, 27, 58);
  };

  const handlePointerDown = (event: PointerEvent): void => {
    pointerX = event.clientX;
    pointerY = event.clientY;
    canvas.setPointerCapture(event.pointerId);

    if (event.pointerType === "touch") {
      touchPoints.set(event.pointerId, {
        x: event.clientX,
        y: event.clientY,
        startedX: event.clientX,
        startedY: event.clientY,
        startedAt: performance.now(),
      });

      if (touchPoints.size === 2) {
        const points = [...touchPoints.values()];
        const first = points[0];
        const second = points[1];
        if (first && second) {
          lastTouchDistance = Math.hypot(first.x - second.x, first.y - second.y);
          lastTouchMidpoint = {
            x: (first.x + second.x) / 2,
            y: (first.y + second.y) / 2,
          };
        }
      }
      return;
    }

    if (event.button === 2) {
      pickAt(event.clientX, event.clientY, true, true);
      return;
    }

    if (event.button === 1 || (event.button === 0 && event.shiftKey)) {
      event.preventDefault();
      mousePanning = true;
      lastMousePoint = {x: event.clientX, y: event.clientY};
    }
  };

  const handlePointerMove = (event: PointerEvent): void => {
    pointerX = event.clientX;
    pointerY = event.clientY;

    if (event.pointerType === "touch") {
      const point = touchPoints.get(event.pointerId);
      if (!point) return;
      point.x = event.clientX;
      point.y = event.clientY;

      if (touchPoints.size >= 2) {
        const points = [...touchPoints.values()];
        const first = points[0];
        const second = points[1];
        if (!first || !second) return;

        const distance = Math.hypot(first.x - second.x, first.y - second.y);
        const midpoint = {
          x: (first.x + second.x) / 2,
          y: (first.y + second.y) / 2,
        };

        camera.radius = clamp(
          camera.radius - (distance - lastTouchDistance) * 0.07,
          27,
          58,
        );
        panOffset.x -= (midpoint.x - lastTouchMidpoint.x) * 0.075;
        panOffset.z += (midpoint.y - lastTouchMidpoint.y) * 0.075;
        panOffset.x = clamp(panOffset.x, -22, 22);
        panOffset.z = clamp(panOffset.z, -22, 22);
        lastTouchDistance = distance;
        lastTouchMidpoint = midpoint;
      }
      return;
    }

    if (mousePanning) {
      panOffset.x -= (event.clientX - lastMousePoint.x) * 0.08;
      panOffset.z += (event.clientY - lastMousePoint.y) * 0.08;
      panOffset.x = clamp(panOffset.x, -22, 22);
      panOffset.z = clamp(panOffset.z, -22, 22);
      lastMousePoint = {x: event.clientX, y: event.clientY};
    }
  };

  const handlePointerUp = (event: PointerEvent): void => {
    if (event.pointerType === "touch") {
      const point = touchPoints.get(event.pointerId);
      const wasOnlyTouch = touchPoints.size === 1;
      touchPoints.delete(event.pointerId);

      if (
        point &&
        wasOnlyTouch &&
        performance.now() - point.startedAt < 450 &&
        Math.hypot(event.clientX - point.startedX, event.clientY - point.startedY) < 12
      ) {
        pickAt(event.clientX, event.clientY, true, false);
      }

      if (touchPoints.size < 2) lastTouchDistance = 0;
      return;
    }

    if (event.button === 0 && !mousePanning) {
      pickAt(event.clientX, event.clientY, false, false);
    }
    mousePanning = false;
  };

  const handlePointerCancel = (event: PointerEvent): void => {
    touchPoints.delete(event.pointerId);
    mousePanning = false;
  };

  const handleResize = (): void => engine.resize();

  canvas.addEventListener("contextmenu", handleContextMenu);
  canvas.addEventListener("wheel", handleWheel, {passive: false});
  canvas.addEventListener("pointerdown", handlePointerDown);
  canvas.addEventListener("pointermove", handlePointerMove);
  canvas.addEventListener("pointerup", handlePointerUp);
  canvas.addEventListener("pointercancel", handlePointerCancel);
  window.addEventListener("keydown", handleKeyDown);
  window.addEventListener("resize", handleResize);

  scene.onBeforeRenderObservable.add(() => {
    const deltaSeconds = Math.min(engine.getDeltaTime() / 1_000, 0.05);

    if (destination) {
      const direction = destination.subtract(player.position);
      direction.y = 0;
      const distance = direction.length();

      if (distance < 0.18) {
        player.position.x = destination.x;
        player.position.z = destination.z;
        destination = null;
        callbacks.onCommand({type: "Stop"});
        publishMove();
      } else {
        direction.normalize();
        player.position.addInPlace(
          direction.scale(Math.min(distance, WALK_SPEED * deltaSeconds)),
        );
        player.rotation.y = Math.atan2(direction.x, direction.z);

        if (performance.now() - lastMovePublished > 100) {
          publishMove();
          lastMovePublished = performance.now();
        }
      }
    }

    if (reconciliationOffset.lengthSquared() > 0.0001) {
      const correction = reconciliationOffset.scale(
        1 - Math.exp(-12 * deltaSeconds),
      );
      player.position.addInPlace(correction);
      reconciliationOffset.subtractInPlace(correction);
    } else {
      reconciliationOffset.setAll(0);
    }

    const rect = canvas.getBoundingClientRect();
    if (!mousePanning && touchPoints.size === 0 && rect.width > 800) {
      const localX = pointerX - rect.left;
      const localY = pointerY - rect.top;
      const edge = 18;
      const edgeSpeed = deltaSeconds * 14;

      if (localX >= 0 && localX < edge) panOffset.x -= edgeSpeed;
      if (localX <= rect.width && localX > rect.width - edge) panOffset.x += edgeSpeed;
      if (localY >= 0 && localY < edge) panOffset.z += edgeSpeed;
      if (localY <= rect.height && localY > rect.height - edge) panOffset.z -= edgeSpeed;
      panOffset.x = clamp(panOffset.x, -22, 22);
      panOffset.z = clamp(panOffset.z, -22, 22);
    }

    const desiredTarget = player.position.add(panOffset);
    camera.setTarget(Vector3.Lerp(camera.target, desiredTarget, 0.1));

    const now = performance.now() / 1_000;
    for (const npc of npcVisuals) {
      const interpolation = 1 - Math.exp(-9 * deltaSeconds);
      npc.root.position.x +=
        (npc.targetPosition.x - npc.root.position.x) * interpolation;
      npc.root.position.z +=
        (npc.targetPosition.z - npc.root.position.z) * interpolation;
      npc.root.position.y = npc.baseY + Math.sin(now * 1.8 + npc.phase) * 0.08;
      npc.root.rotation.y += deltaSeconds * (npc.definition.rare ? 0.08 : 0.18);
      npc.conRing.rotation.y -= deltaSeconds * 0.18;
      if (npc.ring.isVisible) {
        npc.ring.rotation.y += deltaSeconds * 0.8;
      }
    }

    for (const member of partyVisuals) {
      const interpolation = 1 - Math.exp(-10 * deltaSeconds);
      member.root.position.x +=
        (member.targetPosition.x - member.root.position.x) * interpolation;
      member.root.position.z +=
        (member.targetPosition.z - member.root.position.z) * interpolation;
    }
  });

  engine.runRenderLoop(() => scene.render());
  publishMove();

  return {
    castAbility,
    reconcile: position => {
      const authoritative = new Vector3(position.x, player.position.y, position.z);
      const error = authoritative.subtract(player.position);
      error.y = 0;

      if (error.length() > 4) {
        player.position.x = authoritative.x;
        player.position.z = authoritative.z;
        reconciliationOffset.setAll(0);
      } else {
        reconciliationOffset.addInPlace(error);
      }

      publishMove();
    },
    recenter: () => {
      panOffset = Vector3.Zero();
    },
    selectNpc,
    syncNpcs,
    syncParty,
    selectPartyMember,
    dispose: () => {
      canvas.removeEventListener("contextmenu", handleContextMenu);
      canvas.removeEventListener("wheel", handleWheel);
      canvas.removeEventListener("pointerdown", handlePointerDown);
      canvas.removeEventListener("pointermove", handlePointerMove);
      canvas.removeEventListener("pointerup", handlePointerUp);
      canvas.removeEventListener("pointercancel", handlePointerCancel);
      window.removeEventListener("keydown", handleKeyDown);
      window.removeEventListener("resize", handleResize);
      scene.dispose();
      engine.dispose();
    },
  };
}
