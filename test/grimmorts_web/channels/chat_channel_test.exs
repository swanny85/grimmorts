defmodule GrimmortsWeb.ChatChannelTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures
  import Phoenix.ChannelTest

  alias Grimmorts.Characters
  alias Grimmorts.Chat.ModerationRecord
  alias Grimmorts.GameSession
  alias Grimmorts.Groups
  alias GrimmortsWeb.{ChatChannel, GameChannel, GameSocket}

  @endpoint GrimmortsWeb.Endpoint

  setup do
    scope = user_scope_fixture()
    character = character_fixture(scope, %{name: "LanternFox"})
    assert {:ok, selected} = Characters.select_character(scope, character.id)
    token = GameSession.sign(scope.user.id, selected.id)

    {:ok, socket} =
      connect(GameSocket, %{"token" => token, "protocol_version" => 1})

    %{scope: scope, character: selected, socket: socket}
  end

  test "publishes realm chat and tracks the database-backed character presence", %{
    character: character,
    socket: socket
  } do
    assert {:ok, %{}, joined_socket} =
             subscribe_and_join(socket, ChatChannel, "chat:realm", %{})

    assert_push "presence_state", presence_state

    assert get_in(presence_state, [character.id, :metas]) ||
             get_in(presence_state, [character.id, "metas"])

    reference =
      push(joined_socket, "message", %{
        "body" => "Road is clear.",
        "from" => "Spoofed"
      })

    assert_reply reference, :ok, %{channel: "say", status: "sent"}

    assert_broadcast "message", %{
      from: "LanternFox",
      body: "Road is clear.",
      channel: "say"
    }

    assert %ModerationRecord{
             sender_character_id: sender_id,
             sender_name: "LanternFox",
             channel: "say",
             body: "Road is clear."
           } = Repo.get_by!(ModerationRecord, body: "Road is clear.")

    assert sender_id == character.id
  end

  test "rejects joining an arbitrary group topic", %{socket: socket} do
    assert {:error, %{reason: "group_topic_forbidden"}} =
             subscribe_and_join(
               socket,
               ChatChannel,
               "chat:group:" <> Ecto.UUID.generate(),
               %{}
             )
  end

  test "supports help and rate limits chat bursts", %{socket: socket} do
    assert {:ok, %{}, joined_socket} =
             subscribe_and_join(socket, ChatChannel, "chat:realm", %{})

    first = push(joined_socket, "message", %{"body" => "/help"})
    assert_reply first, :ok, %{system: _help}

    second = push(joined_socket, "message", %{"body" => "too soon"})
    assert_reply second, :error, %{reason: "slow_down"}
  end

  test "publishes slash group chat to authenticated party subscribers", %{
    scope: leader_scope,
    character: leader,
    socket: leader_socket
  } do
    member_scope = user_scope_fixture()
    member = character_fixture(member_scope, %{name: "MireWarden"})
    assert {:ok, member} = Characters.select_character(member_scope, member.id)

    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)

    assert {:ok, invite} =
             Groups.invite_character(
               leader_scope,
               party.id,
               leader.id,
               member.name
             )

    assert {:ok, _membership} =
             Groups.accept_invite(member_scope, member.id, invite.id)

    member_token = GameSession.sign(member_scope.user.id, member.id)

    assert {:ok, member_socket} =
             connect(GameSocket, %{"token" => member_token, "protocol_version" => 1})

    assert {:ok, %{}, leader_realm} =
             subscribe_and_join(leader_socket, ChatChannel, "chat:realm", %{})

    assert {:ok, %{}, _member_group} =
             subscribe_and_join(
               member_socket,
               ChatChannel,
               "chat:group:" <> party.id,
               %{}
             )

    reference = push(leader_realm, "message", %{"body" => "/group Hold the pull."})
    assert_reply reference, :ok, %{channel: "group", status: "sent"}

    assert_broadcast "message", %{
      from: "LanternFox",
      body: "Hold the pull.",
      channel: "group"
    }
  end

  test "revokes a group subscription after membership is removed", %{
    scope: leader_scope,
    character: leader
  } do
    member_scope = user_scope_fixture()
    member = character_fixture(member_scope, %{name: "ExiledReed"})
    assert {:ok, member} = Characters.select_character(member_scope, member.id)
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)

    assert {:ok, invite} =
             Groups.invite_character(
               leader_scope,
               party.id,
               leader.id,
               member.name
             )

    assert {:ok, _membership} =
             Groups.accept_invite(member_scope, member.id, invite.id)

    member_token = GameSession.sign(member_scope.user.id, member.id)

    assert {:ok, member_socket} =
             connect(GameSocket, %{"token" => member_token, "protocol_version" => 1})

    assert {:ok, %{}, joined} =
             subscribe_and_join(
               member_socket,
               ChatChannel,
               "chat:group:" <> party.id,
               %{}
             )

    reference = Process.monitor(joined.channel_pid)
    assert {:ok, _membership} = Groups.kick_member(leader_scope, leader.id, member.id)
    send(joined.channel_pid, :revalidate_group_membership)
    party_id = party.id

    assert_push "group_update", %{
      status: "membership_revoked",
      party_id: ^party_id
    }

    assert_receive {:DOWN, ^reference, :process, _pid, :normal}
  end

  test "routes tells only to the named character's private subscription", %{
    socket: sender_socket
  } do
    recipient_scope = user_scope_fixture()
    recipient = character_fixture(recipient_scope, %{name: "MossWhisper"})
    assert {:ok, recipient} = Characters.select_character(recipient_scope, recipient.id)
    recipient_token = GameSession.sign(recipient_scope.user.id, recipient.id)

    {:ok, recipient_socket} =
      connect(GameSocket, %{"token" => recipient_token, "protocol_version" => 1})

    assert {:ok, %{}, sender_joined} =
             subscribe_and_join(sender_socket, ChatChannel, "chat:realm", %{})

    assert {:ok, %{}, _recipient_joined} =
             subscribe_and_join(recipient_socket, ChatChannel, "chat:realm", %{})

    reference =
      push(sender_joined, "message", %{
        "body" => "/tell MossWhisper Meet at the shrine."
      })

    assert_reply reference, :ok, %{status: "sent", to: "MossWhisper"}

    assert_push "message", %{
      channel: "tell",
      from: "LanternFox",
      body: "Meet at the shrine."
    }

    assert %ModerationRecord{
             sender_character_id: sender_id,
             recipient_character_id: recipient_id,
             channel: "tell"
           } = Repo.get_by!(ModerationRecord, body: "Meet at the shrine.")

    assert sender_id != recipient_id
  end

  test "delivers slash invite notices to the recipient's active game channel", %{
    socket: leader_socket
  } do
    member_scope = user_scope_fixture()
    member = character_fixture(member_scope, %{name: "InvitedWillow"})
    assert {:ok, member} = Characters.select_character(member_scope, member.id)
    member_token = GameSession.sign(member_scope.user.id, member.id)

    assert {:ok, member_socket} =
             connect(GameSocket, %{"token" => member_token, "protocol_version" => 1})

    assert {:ok, _reply, _member_game} =
             subscribe_and_join(member_socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    assert {:ok, %{}, leader_realm} =
             subscribe_and_join(leader_socket, ChatChannel, "chat:realm", %{})

    assert_push "presence_state", _presence

    reference =
      push(leader_realm, "message", %{
        "body" => "/invite InvitedWillow"
      })

    assert_reply reference, :ok, %{command: "invite", status: "sent"}

    assert_push "group_update", %{
      status: "invite_received",
      inviter: "LanternFox",
      invite_id: invite_id
    }

    assert {:ok, _uuid} = Ecto.UUID.cast(invite_id)
  end

  test "notifies an active party when a member leaves through slash chat", %{
    scope: leader_scope,
    character: leader,
    socket: leader_socket
  } do
    member_scope = user_scope_fixture()
    member = character_fixture(member_scope, %{name: "DepartingBriar"})
    assert {:ok, member} = Characters.select_character(member_scope, member.id)
    assert {:ok, %{party: party}} = Groups.create_party(leader_scope, leader.id)

    assert {:ok, invite} =
             Groups.invite_character(
               leader_scope,
               party.id,
               leader.id,
               member.name
             )

    assert {:ok, _membership} =
             Groups.accept_invite(member_scope, member.id, invite.id)

    assert {:ok, _reply, _leader_game} =
             subscribe_and_join(leader_socket, GameChannel, "zone:public", %{
               "protocol_version" => 1
             })

    member_token = GameSession.sign(member_scope.user.id, member.id)

    assert {:ok, member_socket} =
             connect(GameSocket, %{"token" => member_token, "protocol_version" => 1})

    assert {:ok, %{}, member_realm} =
             subscribe_and_join(member_socket, ChatChannel, "chat:realm", %{})

    assert_push "presence_state", _presence
    reference = push(member_realm, "message", %{"body" => "/leave"})
    assert_reply reference, :ok, %{command: "leave", status: "completed"}

    assert_push "group_update", %{
      kind: "party_roster",
      status: "leave",
      party_id: party_id
    }

    assert party_id == party.id
  end
end
