defmodule Grimmorts.Protocol.ClientCommand do
  @moduledoc false

  use Protobuf, protoc_gen_elixir_version: "0.15.0", syntax: :proto3

  field :protocol_version, 1, type: :uint32, json_name: "protocolVersion"
  field :client_seq, 2, type: :uint64, json_name: "clientSeq"
  field :server_tick, 3, type: :uint64, json_name: "serverTick"
  field :type, 4, type: :string
  field :actor_id, 5, type: :uint32, json_name: "actorId"
  field :target_id, 6, type: :uint32, json_name: "targetId"
  field :x, 7, type: :sint32
  field :z, 8, type: :sint32
  field :ability_id, 9, type: :string, json_name: "abilityId"
  field :option, 10, type: :string
end
