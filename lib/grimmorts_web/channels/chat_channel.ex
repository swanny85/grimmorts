defmodule GrimmortsWeb.ChatChannel do
  use GrimmortsWeb, :channel

  import Ecto.Query, warn: false

  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters.Character
  alias Grimmorts.Chat
  alias Grimmorts.Chat.Commands
  alias Grimmorts.Groups
  alias Grimmorts.Groups.{Party, PartyMember}
  alias Grimmorts.Realtime.SessionRegistry
  alias Grimmorts.Repo
  alias GrimmortsWeb.Presence

  @max_length 280
  @minimum_interval_ms 400
  @membership_recheck_ms 5_000

  @impl true
  def join("chat:realm", _payload, socket) do
    with {:ok, character} <- authorized_character(socket) do
      subscribe_to_private_messages(character.id)
      send(self(), {:track_realm_presence, character.id, character.name})
      {:ok, chat_socket(socket, character)}
    else
      {:error, reason} -> {:error, %{reason: error_name(reason)}}
    end
  end

  def join("chat:group:" <> party_id, _payload, socket) do
    with {:ok, character} <- authorized_character(socket),
         :ok <- authorize_party_membership(character.id, party_id) do
      Process.send_after(self(), :revalidate_group_membership, @membership_recheck_ms)

      {:ok,
       socket
       |> chat_socket(character)
       |> assign(:party_id, party_id)}
    else
      {:error, reason} -> {:error, %{reason: error_name(reason)}}
    end
  end

  def join("chat:character:" <> character_id, _payload, socket) do
    with true <- character_id == socket.assigns.character_id,
         {:ok, character} <- authorized_character(socket) do
      subscribe_to_private_messages(character.id)
      {:ok, chat_socket(socket, character)}
    else
      _reason -> {:error, %{reason: "private_topic_forbidden"}}
    end
  end

  @impl true
  def handle_in("message", %{"body" => body}, socket)
      when is_binary(body) and byte_size(body) <= @max_length do
    body = String.trim(body)

    with :ok <- nonempty(body),
         {:ok, socket} <- allow_message(socket) do
      dispatch(Commands.parse(body), socket)
    else
      {:error, reason, socket} ->
        {:reply, {:error, %{reason: error_name(reason)}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  def handle_in("message", _payload, socket) do
    {:reply, {:error, %{reason: "invalid_message"}}, socket}
  end

  @impl true
  def handle_info({:private_chat, payload}, socket) do
    push(socket, "message", payload)

    {:noreply,
     socket
     |> assign(:reply_character_id, payload.from_character_id)
     |> assign(:reply_character_name, payload.from)}
  end

  def handle_info({:track_realm_presence, character_id, character_name}, socket) do
    {:ok, _presence} =
      Presence.track(socket, character_id, %{
        character_name: character_name,
        online_at: System.system_time(:second)
      })

    push(socket, "presence_state", Presence.list(socket))
    {:noreply, socket}
  end

  def handle_info(:revalidate_group_membership, socket) do
    case socket.topic do
      "chat:group:" <> party_id ->
        case authorize_party_membership(socket.assigns.character_id, party_id) do
          :ok ->
            Process.send_after(self(), :revalidate_group_membership, @membership_recheck_ms)
            {:noreply, socket}

          {:error, _reason} ->
            push(socket, "group_update", %{
              status: "membership_revoked",
              party_id: party_id
            })

            {:stop, :normal, socket}
        end

      _topic ->
        {:noreply, socket}
    end
  end

  defp dispatch({:message, message}, socket) do
    case socket.topic do
      "chat:realm" ->
        publish("chat:realm", "say", message, socket)

      "chat:group:" <> party_id ->
        publish("chat:group:" <> party_id, "group", message, socket)

      _private_topic ->
        {:reply, {:error, %{reason: "use_tell_for_private_messages"}}, socket}
    end
  end

  defp dispatch({:command, :help, _args}, socket) do
    {:reply,
     {:ok,
      %{
        system:
          "/invite <name> · /accept · /decline · /leave · /kick <name> · " <>
            "/promote <name> · /group <message> · /say <message> · " <>
            "/tell <name> <message> · /reply <message> · /help"
      }}, socket}
  end

  defp dispatch({:command, :say, args}, socket) do
    with {:ok, message} <- message_from(args) do
      publish("chat:realm", "say", message, socket)
    else
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :group, args}, socket) do
    with {:ok, message} <- message_from(args),
         {:ok, party_id} <- current_party_id(socket.assigns.character_id) do
      publish("chat:group:" <> party_id, "group", message, socket)
    else
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :tell, [name | words]}, socket) do
    with {:ok, message} <- message_from(words),
         %Character{} = recipient <- character_by_name(name),
         {:ok, _record} <-
           persist_chat("tell", message, socket,
             recipient_character_id: recipient.id,
             recipient_name: recipient.name
           ) do
      payload = message_payload("tell", message, socket)
      send_private(recipient.id, payload)
      push(socket, "message", Map.put(payload, :to, recipient.name))

      {:reply, {:ok, %{status: "sent", to: recipient.name}},
       socket
       |> assign(:reply_character_id, recipient.id)
       |> assign(:reply_character_name, recipient.name)}
    else
      nil -> {:reply, {:error, %{reason: "character_not_found"}}, socket}
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :tell, _args}, socket) do
    {:reply, {:error, %{reason: "usage_tell_name_message"}}, socket}
  end

  defp dispatch({:command, :reply, args}, socket) do
    with recipient_id when is_binary(recipient_id) <- socket.assigns[:reply_character_id],
         recipient_name when is_binary(recipient_name) <- socket.assigns[:reply_character_name],
         {:ok, message} <- message_from(args),
         {:ok, _record} <-
           persist_chat("tell", message, socket,
             recipient_character_id: recipient_id,
             recipient_name: recipient_name
           ) do
      payload = message_payload("tell", message, socket)
      send_private(recipient_id, payload)
      push(socket, "message", Map.put(payload, :to, recipient_name))
      {:reply, {:ok, %{status: "sent", to: recipient_name}}, socket}
    else
      nil -> {:reply, {:error, %{reason: "no_reply_target"}}, socket}
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :invite, [name]}, socket) do
    with {:ok, party_id} <- leader_party_id(socket),
         {:ok, invite} <-
           Groups.invite_character(
             socket.assigns.current_scope,
             party_id,
             socket.assigns.character_id,
             name
           ) do
      SessionRegistry.notify(
        invite.invited_character_id,
        {:party_invite,
         %{
           status: "invite_received",
           party_id: party_id,
           invite_id: invite.id,
           inviter: socket.assigns.character_name,
           expires_at: invite.expires_at
         }}
      )

      {:reply,
       {:ok,
        %{
          command: "invite",
          status: "sent",
          invite_id: invite.id,
          expires_at: invite.expires_at
        }}, socket}
    else
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :invite, _args}, socket) do
    {:reply, {:error, %{reason: "usage_invite_name"}}, socket}
  end

  defp dispatch({:command, :accept, args}, socket) do
    with {:ok, invite_id} <- pending_invite_id(socket, args) do
      socket
      |> group_command_result(
        :accept,
        Groups.accept_invite(
          socket.assigns.current_scope,
          socket.assigns.character_id,
          invite_id
        )
      )
    else
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :decline, args}, socket) do
    with {:ok, invite_id} <- pending_invite_id(socket, args) do
      socket
      |> group_command_result(
        :decline,
        Groups.decline_invite(
          socket.assigns.current_scope,
          socket.assigns.character_id,
          invite_id
        )
      )
    else
      {:error, reason} -> {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp dispatch({:command, :leave, []}, socket) do
    socket
    |> group_command_result(
      :leave,
      Groups.leave_party(
        socket.assigns.current_scope,
        socket.assigns.character_id
      )
    )
  end

  defp dispatch({:command, :leave, _args}, socket) do
    {:reply, {:error, %{reason: "usage_leave"}}, socket}
  end

  defp dispatch({:command, command, [name]}, socket) when command in [:kick, :promote] do
    case character_by_name(name) do
      %Character{} = target ->
        result =
          case command do
            :kick ->
              Groups.kick_member(
                socket.assigns.current_scope,
                socket.assigns.character_id,
                target.id
              )

            :promote ->
              Groups.promote_member(
                socket.assigns.current_scope,
                socket.assigns.character_id,
                target.id
              )
          end

        group_command_result(
          socket,
          command,
          result,
          [socket.assigns.character_id, target.id]
        )

      nil ->
        {:reply, {:error, %{reason: "character_not_found"}}, socket}
    end
  end

  defp dispatch({:command, command, _args}, socket) when command in [:kick, :promote] do
    {:reply, {:error, %{reason: "usage_#{Atom.to_string(command)}_name"}}, socket}
  end

  defp dispatch({:error, reason}, socket) do
    {:reply, {:error, %{reason: error_name(reason)}}, socket}
  end

  defp publish(topic, channel, message, socket) do
    party_id = if channel == "group", do: socket.assigns[:party_id] || party_id(topic)

    case persist_chat(channel, message, socket, party_id: party_id) do
      {:ok, _record} ->
        GrimmortsWeb.Endpoint.broadcast(
          topic,
          "message",
          message_payload(channel, message, socket)
        )

        {:reply, {:ok, %{status: "sent", channel: channel}}, socket}

      {:error, _changeset} ->
        {:reply, {:error, %{reason: "chat_persistence_failed"}}, socket}
    end
  end

  defp message_payload(channel, message, socket) do
    %{
      channel: channel,
      from_character_id: socket.assigns.character_id,
      from: socket.assigns.character_name,
      body: message,
      sent_at: DateTime.utc_now()
    }
  end

  defp send_private(character_id, payload) do
    Phoenix.PubSub.broadcast(
      Grimmorts.PubSub,
      private_topic(character_id),
      {:private_chat, payload}
    )
  end

  defp subscribe_to_private_messages(character_id) do
    Phoenix.PubSub.subscribe(Grimmorts.PubSub, private_topic(character_id))
  end

  defp private_topic(character_id), do: "chat-private:" <> character_id

  defp persist_chat(channel, message, socket, options) do
    Chat.record_message(:system, %{
      sender_character_id: socket.assigns.character_id,
      recipient_character_id: options[:recipient_character_id],
      party_id: options[:party_id],
      sender_name: socket.assigns.character_name,
      recipient_name: options[:recipient_name],
      channel: channel,
      body: message,
      metadata: %{"topic" => socket.topic}
    })
  end

  defp party_id("chat:group:" <> party_id), do: party_id
  defp party_id(_topic), do: nil

  defp authorized_character(socket) do
    query =
      from character in Character,
        join: user in assoc(character, :user),
        where:
          character.id == ^socket.assigns.character_id and
            character.user_id == ^socket.assigns.user_id and
            not is_nil(character.selected_at),
        preload: [user: user]

    case Repo.one(query) do
      %Character{} = character -> {:ok, character}
      nil -> {:error, :character_not_authorized}
    end
  end

  defp authorize_party_membership(character_id, party_id) do
    with {:ok, party_id} <- Ecto.UUID.cast(party_id) do
      query =
        from member in PartyMember,
          join: party in Party,
          on: party.id == member.party_id,
          where:
            member.character_id == ^character_id and
              party.id == ^party_id and
              party.status == "active",
          select: count(member.id)

      if Repo.one(query) == 1, do: :ok, else: {:error, :group_topic_forbidden}
    else
      :error -> {:error, :group_topic_forbidden}
    end
  end

  defp current_party_id(character_id) do
    query =
      from member in PartyMember,
        join: party in Party,
        on: party.id == member.party_id,
        where: member.character_id == ^character_id and party.status == "active",
        select: party.id,
        limit: 1

    case Repo.one(query) do
      party_id when is_binary(party_id) -> {:ok, party_id}
      nil -> {:error, :not_in_group}
    end
  end

  defp leader_party_id(socket) do
    query =
      from party in Party,
        join: member in PartyMember,
        on: member.party_id == party.id,
        where:
          member.character_id == ^socket.assigns.character_id and
            party.status == "active",
        select: {party.id, party.leader_character_id},
        limit: 1

    case Repo.one(query) do
      {party_id, character_id} when character_id == socket.assigns.character_id ->
        {:ok, party_id}

      {_party_id, _leader_id} ->
        {:error, :leader_only}

      nil ->
        case Groups.create_party(
               socket.assigns.current_scope,
               socket.assigns.character_id
             ) do
          {:ok, %{party: party}} ->
            SessionRegistry.notify(
              socket.assigns.character_id,
              :party_membership_changed
            )

            {:ok, party.id}

          {:error, _operation, reason, _changes} ->
            {:error, reason}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp pending_invite_id(socket, []) do
    case Groups.list_pending_invites(
           socket.assigns.current_scope,
           socket.assigns.character_id
         ) do
      [invite | _rest] -> {:ok, invite.id}
      [] -> {:error, :invite_not_found}
    end
  end

  defp pending_invite_id(_socket, [invite_id]) do
    case Ecto.UUID.cast(invite_id) do
      {:ok, invite_id} -> {:ok, invite_id}
      :error -> {:error, :invalid_invite_id}
    end
  end

  defp pending_invite_id(_socket, _args), do: {:error, :usage_accept_or_decline}

  defp group_command_result(
         socket,
         command,
         result,
         affected_character_ids \\ nil
       ) do
    case result do
      {:ok, value} ->
        publish_party_roster_change(command, value)

        (affected_character_ids || [socket.assigns.character_id])
        |> Enum.uniq()
        |> Enum.each(&SessionRegistry.notify(&1, :party_membership_changed))

        push(socket, "group_update", %{
          command: Atom.to_string(command),
          status: "completed"
        })

        {:reply, {:ok, %{command: Atom.to_string(command), status: "completed"}}, socket}

      {:error, _operation, reason, _changes} ->
        {:reply, {:error, %{reason: error_name(reason)}}, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: error_name(reason)}}, socket}
    end
  end

  defp publish_party_roster_change(
         command,
         %PartyMember{party_id: party_id}
       )
       when command in [:accept, :leave, :kick, :promote] do
    Phoenix.PubSub.broadcast(
      Grimmorts.PubSub,
      "groups:party:#{party_id}",
      {:party_roster_changed, command, party_id}
    )
  end

  defp publish_party_roster_change(_command, _value), do: :ok

  defp chat_socket(socket, character) do
    socket
    |> assign(:character_name, character.name)
    |> assign(:current_scope, Scope.for_user(character.user))
    |> assign(:last_message_at, nil)
    |> assign(:reply_character_id, nil)
    |> assign(:reply_character_name, nil)
  end

  defp character_by_name(name) do
    normalized_name = name |> String.trim() |> String.downcase()
    Repo.get_by(Character, normalized_name: normalized_name)
  end

  defp allow_message(socket) do
    now = System.monotonic_time(:millisecond)

    case socket.assigns[:last_message_at] do
      nil ->
        {:ok, assign(socket, :last_message_at, now)}

      previous when now - previous >= @minimum_interval_ms ->
        {:ok, assign(socket, :last_message_at, now)}

      _previous ->
        {:error, :slow_down, socket}
    end
  end

  defp nonempty(""), do: {:error, :empty_message}
  defp nonempty(_message), do: :ok

  defp message_from([]), do: {:error, :message_required}

  defp message_from(words) do
    message = Enum.join(words, " ")

    if byte_size(message) <= @max_length do
      {:ok, message}
    else
      {:error, :message_too_long}
    end
  end

  defp error_name(%Ecto.Changeset{}), do: "request_invalid"
  defp error_name(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp error_name(reason) when is_binary(reason), do: reason
  defp error_name(_reason), do: "request_failed"
end
