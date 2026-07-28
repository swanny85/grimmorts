defmodule Grimmorts.Protocol.StateFrame do
  @moduledoc false

  use Protobuf, protoc_gen_elixir_version: "0.15.0", syntax: :proto3

  field :protocol_version, 1, type: :uint32, json_name: "protocolVersion"
  field :content_version, 2, type: :string, json_name: "contentVersion"
  field :zone_id, 3, type: :string, json_name: "zoneId"
  field :instance_id, 4, type: :string, json_name: "instanceId"
  field :server_tick, 5, type: :uint64, json_name: "serverTick"
  field :baseline_tick, 6, type: :uint64, json_name: "baselineTick"
  field :acknowledged_client_seq, 7, type: :uint64, json_name: "acknowledgedClientSeq"
  field :full_snapshot, 8, type: :bool, json_name: "fullSnapshot"

  field :entities, 9,
    repeated: true,
    type: Grimmorts.Protocol.EntityState

  field :removed_entity_ids, 10,
    repeated: true,
    type: :uint32,
    json_name: "removedEntityIds"

  field :events_json, 11, type: :bytes, json_name: "eventsJson"
end
