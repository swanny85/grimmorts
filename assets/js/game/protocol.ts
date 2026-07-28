export interface BinaryClientCommand {
  protocolVersion: number;
  clientSeq: number;
  serverTick: number;
  type: string;
  actorId?: number;
  targetId?: number;
  x?: number;
  z?: number;
  abilityId?: string;
  option?: string;
}

export interface DecodedStateFrame {
  protocol_version: number;
  content_version: string;
  zone_id: string;
  instance_id: string;
  server_tick: number;
  baseline_tick: number;
  acknowledged_client_seq: number;
  full_snapshot: boolean;
  entities: Array<Record<string, unknown>>;
  removed_entity_ids: number[];
  events: unknown[];
}

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

export function encodeClientCommand(command: BinaryClientCommand): ArrayBuffer {
  const writer = new ProtoWriter();
  writer.uint32(1, command.protocolVersion);
  writer.uint64(2, command.clientSeq);
  writer.uint64(3, command.serverTick);
  writer.string(4, command.type);
  writer.uint32(5, command.actorId ?? 0);
  writer.uint32(6, command.targetId ?? 0);
  writer.sint32(7, command.x ?? 0);
  writer.sint32(8, command.z ?? 0);
  writer.string(9, command.abilityId ?? "");
  writer.string(10, command.option ?? "");
  return writer.finish();
}

export function decodeStateFrame(payload: ArrayBuffer | Uint8Array): DecodedStateFrame {
  const reader = new ProtoReader(payload);
  const frame: DecodedStateFrame = {
    protocol_version: 0,
    content_version: "",
    zone_id: "",
    instance_id: "",
    server_tick: 0,
    baseline_tick: 0,
    acknowledged_client_seq: 0,
    full_snapshot: false,
    entities: [],
    removed_entity_ids: [],
    events: [],
  };

  while (!reader.done) {
    const {field, wire} = reader.tag();

    switch (field) {
      case 1:
        frame.protocol_version = reader.uint32(wire);
        break;
      case 2:
        frame.content_version = reader.string(wire);
        break;
      case 3:
        frame.zone_id = reader.string(wire);
        break;
      case 4:
        frame.instance_id = reader.string(wire);
        break;
      case 5:
        frame.server_tick = reader.uint64(wire);
        break;
      case 6:
        frame.baseline_tick = reader.uint64(wire);
        break;
      case 7:
        frame.acknowledged_client_seq = reader.uint64(wire);
        break;
      case 8:
        frame.full_snapshot = reader.bool(wire);
        break;
      case 9:
        frame.entities.push(decodeEntity(reader.message(wire)));
        break;
      case 10:
        if (wire === 2) {
          const packed = reader.message(wire);
          while (!packed.done) frame.removed_entity_ids.push(packed.uint32(0));
        } else {
          frame.removed_entity_ids.push(reader.uint32(wire));
        }
        break;
      case 11: {
        const eventsJson = reader.bytes(wire);
        try {
          const decoded = JSON.parse(textDecoder.decode(eventsJson));
          frame.events = Array.isArray(decoded) ? decoded : [];
        } catch {
          frame.events = [];
        }
        break;
      }
      default:
        reader.skip(wire);
    }
  }

  return frame;
}

function decodeEntity(reader: ProtoReader): Record<string, unknown> {
  const entity: Record<string, unknown> = {
    id: 0,
    kind: "unknown",
    name: "Unknown",
    class_id: null,
    npc_id: null,
    level: 1,
    x: 0,
    z: 0,
    hp: 0,
    max_hp: 1,
    resource: 0,
    max_resource: 1,
    target_id: null,
    ultra_rare: false,
    dead: false,
    statuses: [],
    con_color: "yellow",
    group_id: null,
    spirit: false,
    ai_order: null,
    corpse_owner_id: null,
    interaction_id: null,
  };

  while (!reader.done) {
    const {field, wire} = reader.tag();

    switch (field) {
      case 1:
        entity.id = reader.uint32(wire);
        break;
      case 2:
        entity.kind = reader.string(wire);
        break;
      case 3:
        entity.name = reader.string(wire);
        break;
      case 4:
        entity.class_id = emptyToNull(reader.string(wire));
        break;
      case 5:
        entity.npc_id = emptyToNull(reader.string(wire));
        break;
      case 6:
        entity.level = reader.uint32(wire);
        break;
      case 7:
        entity.x = reader.sint32(wire);
        break;
      case 8:
        entity.z = reader.sint32(wire);
        break;
      case 9:
        entity.hp = reader.sint32(wire);
        break;
      case 10:
        entity.max_hp = reader.sint32(wire);
        break;
      case 11:
        entity.resource = reader.sint32(wire);
        break;
      case 12:
        entity.max_resource = reader.sint32(wire);
        break;
      case 13: {
        const targetId = reader.uint32(wire);
        entity.target_id = targetId === 0 ? null : targetId;
        break;
      }
      case 14:
        entity.ultra_rare = reader.bool(wire);
        break;
      case 15:
        entity.dead = reader.bool(wire);
        break;
      case 16:
        (entity.statuses as string[]).push(reader.string(wire));
        break;
      case 17:
        entity.con_color = reader.string(wire);
        break;
      case 18:
        entity.group_id = emptyToNull(reader.string(wire));
        break;
      case 19:
        entity.spirit = reader.bool(wire);
        break;
      case 20:
        entity.ai_order = emptyToNull(reader.string(wire));
        break;
      case 21: {
        const ownerId = reader.uint32(wire);
        entity.corpse_owner_id = ownerId === 0 ? null : ownerId;
        break;
      }
      case 22:
        entity.interaction_id = emptyToNull(reader.string(wire));
        break;
      default:
        reader.skip(wire);
    }
  }

  return entity;
}

function emptyToNull(value: string): string | null {
  return value === "" ? null : value;
}

class ProtoWriter {
  private readonly output: number[] = [];

  uint32(field: number, value: number): void {
    if (value === 0) return;
    this.tag(field, 0);
    this.varint(BigInt(value >>> 0));
  }

  uint64(field: number, value: number): void {
    if (value === 0) return;
    this.tag(field, 0);
    this.varint(BigInt(Math.max(0, Math.trunc(value))));
  }

  sint32(field: number, value: number): void {
    if (value === 0) return;
    this.tag(field, 0);
    const integer = BigInt(value | 0);
    this.varint((integer << 1n) ^ (integer >> 31n));
  }

  string(field: number, value: string): void {
    if (value === "") return;
    const bytes = textEncoder.encode(value);
    this.tag(field, 2);
    this.varint(BigInt(bytes.byteLength));
    this.output.push(...bytes);
  }

  finish(): ArrayBuffer {
    return Uint8Array.from(this.output).buffer;
  }

  private tag(field: number, wire: number): void {
    this.varint(BigInt((field << 3) | wire));
  }

  private varint(value: bigint): void {
    let remaining = BigInt.asUintN(64, value);

    while (remaining > 0x7fn) {
      this.output.push(Number((remaining & 0x7fn) | 0x80n));
      remaining >>= 7n;
    }

    this.output.push(Number(remaining));
  }
}

class ProtoReader {
  private readonly data: Uint8Array;
  private offset = 0;

  constructor(payload: ArrayBuffer | Uint8Array) {
    this.data =
      payload instanceof Uint8Array
        ? payload
        : new Uint8Array(payload);
  }

  get done(): boolean {
    return this.offset >= this.data.byteLength;
  }

  tag(): {field: number; wire: number} {
    const tag = Number(this.varint());
    if (tag === 0) throw new Error("Invalid protobuf tag");
    return {field: tag >>> 3, wire: tag & 0x07};
  }

  uint32(wire: number): number {
    this.expectWire(wire, 0);
    return Number(this.varint() & 0xffff_ffffn);
  }

  uint64(wire: number): number {
    this.expectWire(wire, 0);
    const value = this.varint();
    if (value > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw new Error("Protocol uint64 exceeds JavaScript safe integer range");
    }
    return Number(value);
  }

  sint32(wire: number): number {
    this.expectWire(wire, 0);
    const value = this.varint();
    return Number((value >> 1n) ^ -(value & 1n));
  }

  bool(wire: number): boolean {
    return this.uint32(wire) !== 0;
  }

  string(wire: number): string {
    return textDecoder.decode(this.bytes(wire));
  }

  bytes(wire: number): Uint8Array {
    this.expectWire(wire, 2);
    const length = this.length();
    const end = this.offset + length;
    if (end > this.data.byteLength) throw new Error("Truncated protobuf bytes");
    const bytes = this.data.subarray(this.offset, end);
    this.offset = end;
    return bytes;
  }

  message(wire: number): ProtoReader {
    return new ProtoReader(this.bytes(wire));
  }

  skip(wire: number): void {
    switch (wire) {
      case 0:
        this.varint();
        return;
      case 1:
        this.advance(8);
        return;
      case 2:
        this.advance(this.length());
        return;
      case 5:
        this.advance(4);
        return;
      default:
        throw new Error(`Unsupported protobuf wire type ${wire}`);
    }
  }

  private expectWire(actual: number, expected: number): void {
    if (actual !== expected) {
      throw new Error(`Unexpected protobuf wire type ${actual}; expected ${expected}`);
    }
  }

  private length(): number {
    const length = this.varint();
    if (length > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw new Error("Protocol length exceeds JavaScript safe integer range");
    }
    return Number(length);
  }

  private advance(length: number): void {
    const next = this.offset + length;
    if (next > this.data.byteLength) throw new Error("Truncated protobuf field");
    this.offset = next;
  }

  private varint(): bigint {
    let value = 0n;
    let shift = 0n;

    while (this.offset < this.data.byteLength && shift <= 63n) {
      const byte = this.data[this.offset++];
      if (byte === undefined) break;
      value |= BigInt(byte & 0x7f) << shift;
      if ((byte & 0x80) === 0) return value;
      shift += 7n;
    }

    throw new Error("Truncated protobuf varint");
  }
}
