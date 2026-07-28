defmodule Grimmorts.Protocol.EntityState do
  @moduledoc false

  use Protobuf, protoc_gen_elixir_version: "0.15.0", syntax: :proto3

  field :id, 1, type: :uint32
  field :kind, 2, type: :string
  field :name, 3, type: :string
  field :class_id, 4, type: :string, json_name: "classId"
  field :npc_id, 5, type: :string, json_name: "npcId"
  field :level, 6, type: :uint32
  field :x, 7, type: :sint32
  field :z, 8, type: :sint32
  field :hp, 9, type: :sint32
  field :max_hp, 10, type: :sint32, json_name: "maxHp"
  field :resource, 11, type: :sint32
  field :max_resource, 12, type: :sint32, json_name: "maxResource"
  field :target_id, 13, type: :uint32, json_name: "targetId"
  field :ultra_rare, 14, type: :bool, json_name: "ultraRare"
  field :dead, 15, type: :bool
  field :statuses, 16, repeated: true, type: :string
  field :con_color, 17, type: :string, json_name: "conColor"
  field :group_id, 18, type: :string, json_name: "groupId"
  field :spirit, 19, type: :bool
  field :ai_order, 20, type: :string, json_name: "aiOrder"
  field :corpse_owner_id, 21, type: :uint32, json_name: "corpseOwnerId"
  field :interaction_id, 22, type: :string, json_name: "interactionId"
end
