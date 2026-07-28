defmodule Grimmorts.Protocol.Codec do
  @moduledoc """
  Transport-independent Protocol Buffers codec for authoritative game frames.
  """

  alias Grimmorts.Protocol.ClientCommand
  alias Grimmorts.Protocol.EntityState
  alias Grimmorts.Protocol.StateFrame

  @spec encode_snapshot(map(), keyword()) :: binary()
  def encode_snapshot(snapshot, opts \\ []) do
    frame = %StateFrame{
      protocol_version: snapshot.protocol_version,
      content_version: snapshot.content_version,
      zone_id: snapshot.zone_id,
      instance_id: snapshot.instance_id,
      server_tick: snapshot.server_tick,
      baseline_tick: Keyword.get(opts, :baseline_tick, 0),
      acknowledged_client_seq: Keyword.get(opts, :acknowledged_client_seq, 0),
      full_snapshot: Keyword.get(opts, :full_snapshot, true),
      entities: Enum.map(snapshot.entities, &entity_message/1),
      removed_entity_ids: Keyword.get(opts, :removed_entity_ids, []),
      events_json: Jason.encode!(snapshot.events)
    }

    frame
    |> StateFrame.encode()
    |> IO.iodata_to_binary()
  end

  @spec decode_command(binary()) :: {:ok, map()} | {:error, term()}
  def decode_command(binary) when is_binary(binary) do
    command = ClientCommand.decode(binary)

    {:ok,
     %{
       "protocol_version" => command.protocol_version,
       "actor_id" => command.actor_id,
       "client_seq" => command.client_seq,
       "server_tick" => command.server_tick,
       "type" => command.type,
       "payload" => %{
         "target_id" => command.target_id,
         "x" => command.x,
         "z" => command.z,
         "ability_id" => command.ability_id,
         "option" => command.option,
         "anchor" => command.option
       }
     }}
  rescue
    error -> {:error, error}
  end

  defp entity_message(entity) do
    %EntityState{
      id: entity.id,
      kind: Atom.to_string(entity.kind),
      name: entity.name,
      class_id: entity.class_id || "",
      npc_id: entity.npc_id || "",
      level: entity.level,
      x: entity.x,
      z: entity.z,
      hp: entity.hp,
      max_hp: entity.max_hp,
      resource: entity.resource,
      max_resource: entity.max_resource,
      target_id: entity.target_id || 0,
      ultra_rare: entity.ultra_rare,
      dead: entity.dead,
      statuses: Enum.map(entity.statuses, &to_string/1),
      con_color: Map.get(entity, :con_color, ""),
      group_id: Map.get(entity, :group_id) || "",
      spirit: Map.get(entity, :spirit, false),
      ai_order: Map.get(entity, :ai_order) || "",
      corpse_owner_id: Map.get(entity, :corpse_owner_id) || 0,
      interaction_id: Map.get(entity, :interaction_id) || ""
    }
  end
end
