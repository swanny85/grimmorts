defmodule Grimmorts.Protocol.CodecTest do
  use ExUnit.Case, async: true

  alias Grimmorts.Protocol.ClientCommand
  alias Grimmorts.Protocol.Codec
  alias Grimmorts.Protocol.StateFrame

  test "decodes a protobuf command into an authoritative intention" do
    bytes =
      %ClientCommand{
        protocol_version: 1,
        client_seq: 12,
        server_tick: 40,
        type: "move_to",
        x: 140,
        z: -220
      }
      |> ClientCommand.encode()
      |> IO.iodata_to_binary()

    assert {:ok, command} = Codec.decode_command(bytes)
    assert command["client_seq"] == 12
    assert command["payload"]["x"] == 140
  end

  test "encodes a complete state frame" do
    snapshot = %{
      protocol_version: 1,
      content_version: "v1",
      zone_id: "gloamreach",
      instance_id: "gloamreach-1",
      server_tick: 10,
      entities: [
        %{
          id: 1,
          kind: :player,
          name: "Aster",
          class_id: "vanguard",
          npc_id: nil,
          level: 1,
          x: 0,
          z: 0,
          hp: 100,
          max_hp: 100,
          resource: 100,
          max_resource: 100,
          target_id: nil,
          group_id: "party-1",
          con_color: "yellow",
          ultra_rare: false,
          dead: false,
          spirit: false,
          ai_order: nil,
          corpse_owner_id: nil,
          interaction_id: "road_warden",
          statuses: []
        }
      ],
      events: []
    }

    frame = snapshot |> Codec.encode_snapshot() |> StateFrame.decode()
    assert frame.zone_id == "gloamreach"
    assert frame.full_snapshot

    assert [
             %{
               name: "Aster",
               group_id: "party-1",
               con_color: "yellow",
               interaction_id: "road_warden"
             }
           ] = frame.entities
  end
end
