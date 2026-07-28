defmodule GrimmortsWeb.GameChannelTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures
  import Phoenix.ChannelTest

  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.GameSession
  alias Grimmorts.Groups
  alias Grimmorts.Protocol.{ClientCommand, StateFrame}
  alias Grimmorts.Realtime.SessionRegistry
  alias Grimmorts.Rewards.Receipt
  alias Grimmorts.Repo
  alias Grimmorts.World.{Manager, ZoneAssignment, ZoneServer}
  alias GrimmortsWeb.{GameChannel, GameSocket}

  @endpoint GrimmortsWeb.Endpoint

  setup do
    scope = user_scope_fixture()
    character = character_fixture(scope, %{name: "TrueAster", class_key: "cleric"})
    assert {:ok, selected} = Characters.select_character(scope, character.id)
    token = GameSession.sign(scope.user.id, selected.id)

    {:ok, socket} =
      connect(GameSocket, %{
        "token" => token,
        "protocol_version" => GameSession.protocol_version()
      })

    %{scope: scope, character: selected, token: token, socket: socket}
  end

  test "loads the owned selected character and ignores spoofed identity", %{socket: socket} do
    assert {:ok, reply, _joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1,
               "name" => "Spoofed",
               "class_id" => "wizard",
               "level" => 5
             })

    player = Enum.find(reply.snapshot.entities, &(&1.id == reply.network_id))
    assert player.name == "TrueAster"
    assert player.class_id == "cleric"
    assert player.level == 1
  end

  test "keeps a discovered remote port anchor in the viewer's minimap snapshot", %{
    character: character,
    socket: socket
  } do
    character
    |> Character.checkpoint_changeset(%{
      unlocked_anchors: ["lanternwatch", "ashen_hollow"]
    })
    |> Repo.update!()

    assert {:ok, reply, _joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    assert Enum.any?(reply.snapshot.entities, fn entity ->
             entity.kind == :anchor and entity.anchor_id == "ashen_hollow"
           end)
  end

  test "rejects a signed account and character pair that does not own the character", %{
    character: character
  } do
    other_scope = user_scope_fixture()
    token = GameSession.sign(other_scope.user.id, character.id)

    assert {:ok, socket} =
             connect(GameSocket, %{"token" => token, "protocol_version" => 1})

    assert {:error, %{reason: "character_not_authorized"}} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })
  end

  test "rejects the wrong join protocol", %{socket: socket} do
    assert {:error, %{reason: "protocol_version_mismatch"}} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 2
             })
  end

  test "rejects duplicate command sequences before they reach simulation", %{socket: socket} do
    assert {:ok, reply, joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    command = %{
      "protocol_version" => 1,
      "client_seq" => 1,
      "server_tick" => reply.snapshot.server_tick,
      "type" => "Stop"
    }

    reference = push(joined_socket, "command", command)
    assert_reply reference, :ok, %{accepted: true, client_seq: 1}

    duplicate_reference = push(joined_socket, "command", command)

    assert_reply duplicate_reference, :error, %{
      accepted: false,
      reason: "duplicate_command",
      client_seq: 1
    }
  end

  test "enforces protocol versions on binary commands", %{socket: socket} do
    assert {:ok, reply, joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    bytes =
      %ClientCommand{
        protocol_version: 2,
        client_seq: 1,
        server_tick: reply.snapshot.server_tick,
        type: "stop"
      }
      |> ClientCommand.encode()
      |> IO.iodata_to_binary()

    reference = push(joined_socket, "command_binary", {:binary, bytes})
    assert_reply reference, :error, %{reason: "protocol_version_mismatch"}
  end

  test "a reconnect using the same active token supersedes the prior channel", %{
    socket: first_socket,
    token: token
  } do
    assert {:ok, first_reply, first_joined} =
             subscribe_and_join(first_socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    assert {:ok, second_socket} =
             connect(GameSocket, %{"token" => token, "protocol_version" => 1})

    assert {:ok, second_reply, second_joined} =
             subscribe_and_join(second_socket, GameChannel, "zone:public", %{
               "protocol_version" => 1,
               "last_server_tick" => first_reply.snapshot.server_tick
             })

    assert_push "session_replaced", %{reason: "new_gameplay_session"}
    assert second_reply.reconnect.mode == "resume"
    assert second_reply.reconnect.from_tick == first_reply.snapshot.server_tick

    assert is_pid(second_joined.channel_pid)
    assert is_pid(first_joined.channel_pid)
  end

  test "an active channel rejoins a supervised zone after its process crashes", %{
    character: character,
    socket: socket
  } do
    assert {:ok, first_reply, joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1,
               "binary_frames" => true
             })

    instance_id = joined_socket.assigns.instance_id
    old_zone_pid = joined_socket.assigns.zone_pid
    reward_count = Repo.aggregate(Receipt, :count)
    old_zone_reference = Process.monitor(old_zone_pid)

    Process.exit(old_zone_pid, :kill)

    assert_receive {:DOWN, ^old_zone_reference, :process, ^old_zone_pid, :killed}

    assert_push "zone_transfer", %{
      status: "recovering",
      reason: "zone_restart",
      instance_id: ^instance_id
    }

    assert_push "zone_transfer", %{
      status: "recovered",
      reason: "zone_restart",
      instance_id: ^instance_id,
      network_id: recovered_network_id,
      server_tick: recovered_server_tick
    }

    assert_push "state_binary", {:binary, recovered_bytes}, 2_000
    recovered_snapshot = StateFrame.decode(recovered_bytes)
    assert recovered_snapshot.full_snapshot
    assert recovered_snapshot.server_tick > first_reply.snapshot.server_tick

    recovered_player =
      Enum.find(recovered_snapshot.entities, &(&1.name == character.name))

    assert recovered_player
    assert recovered_network_id == recovered_player.id
    assert recovered_server_tick == recovered_snapshot.server_tick

    assert {:ok, authoritative_player} =
             eventually_character_entity(instance_id, character.id)

    assert authoritative_player.id == recovered_network_id
    assert Process.alive?(joined_socket.channel_pid)

    assert SessionRegistry.owner?(
             character.id,
             joined_socket.assigns.game_session_id,
             joined_socket.channel_pid
           )

    assert Repo.aggregate(Receipt, :count) == reward_count
  end

  test "a death frame durably checkpoints spirit, debt, and corpse before delivery", %{
    character: character,
    socket: socket
  } do
    previous_setting =
      Application.get_env(:grimmorts, :channel_checkpoints_enabled, true)

    Application.put_env(:grimmorts, :channel_checkpoints_enabled, true)

    on_exit(fn ->
      Application.put_env(
        :grimmorts,
        :channel_checkpoints_enabled,
        previous_setting
      )
    end)

    assert {:ok, reply, joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    player = Enum.find(reply.snapshot.entities, &(&1.id == reply.network_id))
    death_tick = reply.snapshot.server_tick + 10

    spirit = %{
      player
      | hp: 1,
        resource: 0,
        spirit: true,
        xp_debt: 50,
        x: -3_900,
        z: 27_800
    }

    corpse =
      Map.merge(player, %{
        id: 1_900_000_000,
        kind: :corpse,
        name: "#{player.name}'s corpse",
        class_id: nil,
        hp: 1,
        max_hp: 1,
        x: 8_200,
        z: 41_600,
        corpse_owner_id: player.id,
        corpse_move_tick: death_tick + 36_000,
        spirit: false
      })

    snapshot = %{
      reply.snapshot
      | server_tick: death_tick,
        entities: [spirit, corpse],
        events: [
          %{
            type: "death",
            entity_id: player.id,
            entity_kind: "player",
            corpse_id: corpse.id
          }
        ]
    }

    send(joined_socket.channel_pid, {:zone_snapshot, snapshot})

    assert_push "state_delta", %{server_tick: ^death_tick}

    assignment = Repo.get_by!(ZoneAssignment, character_id: character.id)
    assert assignment.checkpoint["spirit"]
    assert assignment.checkpoint["corpse"]["x"] == 8_200
    assert assignment.checkpoint["corpse"]["remaining_ticks"] == 36_000
    assert Repo.get!(Character, character.id).experience_debt == 50
  end

  test "forwards durable party roster and hireling billing changes", %{
    scope: scope,
    character: character,
    socket: socket
  } do
    assert {:ok, %{party: party}} = Groups.create_party(scope, character.id)

    assert {:ok, contract} =
             Groups.hire(scope, party.id, character.id, %{
               npc_key: "dawn_mender",
               role_key: "healer",
               periodic_fee: 42
             })

    assert {:ok, _reply, joined_socket} =
             subscribe_and_join(socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    send(
      joined_socket.channel_pid,
      {:party_roster_changed, :promote, party.id}
    )

    assert_push "group_update", %{
      kind: "party_roster",
      status: "promote",
      party_id: party_id
    }

    assert party_id == party.id

    send(
      joined_socket.channel_pid,
      {:hireling_billing, :grace, contract}
    )

    assert_push "group_update", %{
      kind: "hireling_billing",
      status: "grace",
      contract_id: contract_id,
      periodic_fee: 42
    }

    assert contract_id == contract.id

    send(
      joined_socket.channel_pid,
      {:loot_offer, %{status: "available", kill_id: "kill-1"}}
    )

    assert_push "loot_offer", %{status: "available", kill_id: "kill-1"}
  end

  test "moves an active member into the leader's overflow instance when a party forms", %{
    scope: leader_scope,
    character: leader,
    socket: leader_socket
  } do
    assert {:ok, _leader_reply, leader_game} =
             subscribe_and_join(leader_socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    leader_instance_id = leader_game.assigns.instance_id
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)
    assert {:ok, ^leader_instance_id} = Manager.instance_for_party(party.id)

    filler_count = max(54 - ZoneServer.player_count(leader_instance_id), 0)

    if filler_count > 0 do
      Enum.each(1..filler_count, fn index ->
        assert {:ok, _join} =
                 ZoneServer.join(
                   leader_instance_id,
                   %{
                     durable_id: "overflow-filler-#{index}",
                     name: "Overflow Filler #{index}",
                     class_id: "vanguard"
                   },
                   self()
                 )
      end)
    end

    member_scope = user_scope_fixture()
    member = character_fixture(member_scope, %{name: "OverflowWillow"})
    assert {:ok, member} = Characters.select_character(member_scope, member.id)
    member_token = GameSession.sign(member_scope.user.id, member.id)

    assert {:ok, member_socket} =
             connect(GameSocket, %{
               "token" => member_token,
               "protocol_version" => 1
             })

    assert {:ok, _member_reply, member_game} =
             subscribe_and_join(member_socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    member_instance_id = member_game.assigns.instance_id
    refute member_instance_id == leader_instance_id

    assert {:ok, invite} =
             Groups.invite_character(
               leader_scope,
               party.id,
               leader.id,
               member.name
             )

    assert {:ok, _membership} =
             Groups.accept_invite(member_scope, member.id, invite.id)

    send(member_game.channel_pid, :party_membership_changed)

    assert_push "zone_transfer", %{
      status: "transferred",
      reason: "party_co_location",
      instance_id: ^leader_instance_id,
      network_id: transferred_network_id
    }

    assert_push "full_snapshot", %{
      full_snapshot: true,
      entities: transferred_entities
    }

    assert Enum.any?(transferred_entities, &(&1.id == transferred_network_id))

    assert {:ok, transferred} =
             eventually_character_entity(leader_instance_id, member.id)

    assert transferred.group_id == party.id
    assert eventually_character_missing(member_instance_id, member.id)
    assert Process.alive?(member_game.channel_pid)
  end

  defp eventually_character_entity(instance_id, character_id, attempts \\ 50)

  defp eventually_character_entity(_instance_id, _character_id, 0), do: :error

  defp eventually_character_entity(instance_id, character_id, attempts) do
    case ZoneServer.character_entity(instance_id, character_id) do
      {:ok, _entity} = found ->
        found

      :error ->
        Process.sleep(10)
        eventually_character_entity(instance_id, character_id, attempts - 1)
    end
  catch
    :exit, _reason ->
      Process.sleep(10)
      eventually_character_entity(instance_id, character_id, attempts - 1)
  end

  defp eventually_character_missing(instance_id, character_id, attempts \\ 50)

  defp eventually_character_missing(_instance_id, _character_id, 0), do: false

  defp eventually_character_missing(instance_id, character_id, attempts) do
    case ZoneServer.character_entity(instance_id, character_id) do
      :error ->
        true

      {:ok, _entity} ->
        Process.sleep(10)
        eventually_character_missing(instance_id, character_id, attempts - 1)
    end
  catch
    :exit, _reason ->
      true
  end
end
