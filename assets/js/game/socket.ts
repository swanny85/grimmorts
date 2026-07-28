import {Socket, type Channel} from "phoenix";

import {normalizePartyId, partyChatTopic} from "./chat";
import {worldToServerCentimetres} from "./coordinates";
import {FrameEventDeduper} from "./events";
import {decodeStateFrame, encodeClientCommand} from "./protocol";
import type {ClientCommandWithoutSequence, ConnectionStatus} from "./types";

type StatusListener = (status: ConnectionStatus) => void;
type EventListener = (event: string, payload: unknown) => void;

interface CharacterIdentity {
  name: string;
  classId: string;
  level: number;
}

export class GameConnection {
  private socket: Socket | null = null;
  private channel: Channel | null = null;
  private chatChannel: Channel | null = null;
  private partyChatChannel: Channel | null = null;
  private partyId: string | null = null;
  private readonly frameEvents = new FrameEventDeduper();
  private sequence = 0;
  private lastServerTick = 0;
  private status: ConnectionStatus = "connecting";
  private destroyed = false;

  constructor(
    private readonly token: string,
    private readonly character: CharacterIdentity,
    private readonly onStatus: StatusListener,
    private readonly onEvent: EventListener,
  ) {}

  connect(): void {
    this.destroyed = false;
    this.setStatus("connecting");

    this.socket = new Socket("/game_socket", {
      params: () => ({token: this.token, protocol_version: 1}),
      timeout: 2_000,
    });

    this.socket.onError(() => {
      if (!this.destroyed) this.setStatus("connecting");
    });
    this.socket.onClose(() => {
      if (!this.destroyed) this.setStatus("connecting");
    });
    this.socket.connect();

    // Phoenix accepts a params callback for rejoins even though its bundled
    // TypeScript declaration currently narrows this argument to an object.
    const joinParams = (() => ({
      protocol_version: 1,
      name: this.character.name,
      class_id: this.character.classId,
      level: this.character.level,
      binary_frames: true,
      last_server_tick: this.lastServerTick,
    })) as unknown as Record<string, unknown>;

    this.channel = this.socket.channel("zone:public", joinParams);

    this.channel.on("state_delta", payload => {
      this.captureServerTick(payload);
      this.onEvent("StateDelta", payload);
      this.emitFrameEvents(payload);
    });
    this.channel.on("full_snapshot", payload => {
      this.captureServerTick(payload);
      this.onEvent("FullSnapshot", payload);
      this.emitFrameEvents(payload);
    });
    this.channel.on("state_binary", payload => {
      if (!(payload instanceof ArrayBuffer)) return;

      try {
        const frame = decodeStateFrame(payload);
        this.captureServerTick(frame);
        this.onEvent(frame.full_snapshot ? "FullSnapshot" : "StateDelta", frame);
        this.emitFrameEvents(frame);
      } catch (error) {
        console.error("Could not decode authoritative state frame.", error);
        this.onEvent("ProtocolError", {reason: "invalid_state_frame"});
      }
    });
    this.channel.on("command_result", payload => this.onEvent("CommandResult", payload));
    this.channel.on("combat_event", payload => this.onEvent("CombatEvent", payload));
    this.channel.on("loot_offer", payload => this.onEvent("LootOffer", payload));
    this.channel.on("group_update", payload => this.onEvent("GroupUpdate", payload));
    this.channel.on("zone_transfer", payload => {
      const status =
        typeof payload === "object" && payload !== null && "status" in payload
          ? payload.status
          : null;

      if (status === "recovering") this.setStatus("connecting");
      if (status === "recovered") this.setStatus("online");
      this.onEvent("ZoneTransfer", payload);
    });
    this.channel.on("session_replaced", payload => {
      this.fallBackToDemo();
      this.onEvent("SessionReplaced", payload);
    });
    this.channel.on("phx_error", () => {
      if (!this.destroyed) this.setStatus("connecting");
    });

    this.chatChannel = this.socket.channel("chat:realm", {protocol_version: 1});
    this.chatChannel.on("message", payload => this.onEvent("ChatMessage", payload));
    this.chatChannel.on("group_update", payload =>
      this.onEvent("GroupUpdate", payload),
    );
    this.chatChannel.join(2_000);
    this.connectPartyChat();

    this.channel
      .join(2_000)
      .receive("ok", payload => {
        this.captureServerTick(payload);
        this.setStatus("online");
        this.onEvent("JoinSnapshot", payload);
        this.emitFrameEvents(payload);
      })
      .receive("error", () => this.fallBackToDemo())
      .receive("timeout", () => this.fallBackToDemo());
  }

  send(command: ClientCommandWithoutSequence): void {
    const payload = this.toWireCommand(command, ++this.sequence);

    if (this.status === "online" && this.channel) {
      if (this.isBinaryCommand(command)) {
        const commandPayload = payload.payload as Record<string, unknown>;
        const bytes = encodeClientCommand({
          protocolVersion: payload.protocol_version as number,
          clientSeq: payload.client_seq as number,
          serverTick: payload.server_tick as number,
          type: payload.type as string,
          targetId: commandPayload.target_id as number | undefined,
          x: commandPayload.x as number | undefined,
          z: commandPayload.z as number | undefined,
          abilityId: commandPayload.ability_id as string | undefined,
          option: commandPayload.option as string | undefined,
        });

        this.channel
          .push("command_binary", bytes)
          .receive("error", result => this.onEvent("CommandResult", result));
      } else {
        this.channel
          .push("command", payload)
          .receive("ok", result => this.onEvent("CommandResult", result))
          .receive("error", result => this.onEvent("CommandResult", result));
      }
    } else {
      this.onEvent("DemoCommand", payload);
    }
  }

  sendChat(message: string): void {
    if (this.status === "online" && this.chatChannel) {
      this.chatChannel
        .push("message", {body: message})
        .receive("ok", result => this.onEvent("ChatResult", result))
        .receive("error", result => this.onEvent("ChatError", result));
    } else {
      this.onEvent("DemoChat", {body: message});
    }
  }

  setPartyId(partyId: string | null): void {
    const nextPartyId = normalizePartyId(partyId);

    if (nextPartyId === this.partyId) return;

    this.partyId = nextPartyId;
    this.partyChatChannel?.leave();
    this.partyChatChannel = null;
    this.connectPartyChat();
  }

  destroy(): void {
    this.destroyed = true;
    this.partyChatChannel?.leave();
    this.chatChannel?.leave();
    this.channel?.leave();
    this.socket?.disconnect();
    this.partyChatChannel = null;
    this.chatChannel = null;
    this.channel = null;
    this.socket = null;
  }

  private fallBackToDemo(): void {
    if (this.destroyed || this.status === "demo") return;

    this.setStatus("demo");
    this.onEvent("DemoReady", {tick: 0});
  }

  private captureServerTick(payload: unknown): void {
    if (!payload || typeof payload !== "object") return;

    const record = payload as Record<string, unknown>;
    const snapshot =
      record.snapshot && typeof record.snapshot === "object"
        ? (record.snapshot as Record<string, unknown>)
        : record;
    const tick = snapshot.server_tick;

    if (typeof tick === "number" && Number.isSafeInteger(tick)) {
      this.lastServerTick = Math.max(this.lastServerTick, tick);
    }
  }

  private toWireCommand(
    command: ClientCommandWithoutSequence,
    sequence: number,
  ): Record<string, unknown> {
    const envelope = {
      protocol_version: 1,
      client_seq: sequence,
      server_tick: this.lastServerTick,
    };

    switch (command.type) {
      case "MoveTo": {
        const destination = worldToServerCentimetres(command);
        return {
          ...envelope,
          type: "move_to",
          payload: {
            x: destination.x,
            z: destination.z,
          },
        };
      }
      case "Stop":
        return {...envelope, type: "stop", payload: {}};
      case "SelectTarget":
        return {
          ...envelope,
          type: "select_target",
          payload: {target_id: this.entityId(command.entity_id)},
        };
      case "BasicAttack":
        return {
          ...envelope,
          type: "basic_attack",
          payload: {target_id: this.entityId(command.entity_id)},
        };
      case "CastAbility": {
        const groundPosition =
          command.x === undefined || command.z === undefined
            ? undefined
            : worldToServerCentimetres({x: command.x, z: command.z});

        return {
          ...envelope,
          type: "cast_ability",
          payload: {
            ability_id: command.ability,
            target_id: command.target_id ? this.entityId(command.target_id) : undefined,
            x: groundPosition?.x,
            z: groundPosition?.z,
            option: command.anchor,
          },
        };
      }
      case "Interact":
        return {
          ...envelope,
          type: "interact",
          payload: {target_id: this.entityId(command.entity_id)},
        };
      case "LootDecision":
        return {
          ...envelope,
          type: "loot_decision",
          payload: {loot_id: command.loot_id, option: command.decision},
        };
      case "HirelingOrder":
        return {
          ...envelope,
          type: "hireling_order",
          payload: {hireling_id: command.hireling_id, option: command.order},
        };
    }
  }

  private entityId(value: string): number {
    const id = Number.parseInt(value, 10);
    return Number.isSafeInteger(id) && id > 0 ? id : 0;
  }

  private isBinaryCommand(command: ClientCommandWithoutSequence): boolean {
    return (
      command.type === "MoveTo" ||
      command.type === "Stop" ||
      command.type === "SelectTarget" ||
      command.type === "BasicAttack" ||
      command.type === "CastAbility" ||
      command.type === "Interact"
    );
  }

  private connectPartyChat(): void {
    if (!this.socket || !this.partyId || this.partyChatChannel) return;

    const topic = partyChatTopic(this.partyId);
    if (!topic) return;

    const channel = this.socket.channel(topic, {
      protocol_version: 1,
    });
    channel.on("message", payload => this.onEvent("ChatMessage", payload));
    channel
      .join(2_000)
      .receive("error", payload => this.onEvent("ChatError", payload))
      .receive("timeout", () =>
        this.onEvent("ChatError", {reason: "group_chat_timeout"}),
      );
    this.partyChatChannel = channel;
  }

  private emitFrameEvents(payload: unknown): void {
    for (const event of this.frameEvents.consume(payload, this.lastServerTick)) {
      this.onEvent("CombatEvent", event);
    }
  }

  private setStatus(status: ConnectionStatus): void {
    this.status = status;
    this.onStatus(status);
  }
}
