defmodule GrimmortsWeb.GameChannel do
  use GrimmortsWeb, :channel

  import Ecto.Query, warn: false
  require Logger

  alias Grimmorts.Characters.Character
  alias Grimmorts.Content.Con
  alias Grimmorts.GameSession
  alias Grimmorts.Groups.{Party, PartyMember}
  alias Grimmorts.Protocol.Codec
  alias Grimmorts.Realtime.{FrameHistory, SessionRegistry}
  alias Grimmorts.Repo
  alias Grimmorts.World
  alias Grimmorts.World.{Checkpoints, ZoneServer}

  @commands_per_second 40
  @interest_radius 6_000
  @slow_transport_queue 32
  @checkpoint_every_ticks 600
  @zone_recovery_initial_delay_ms 10
  @zone_recovery_max_delay_ms 1_000

  @command_types %{
    "MoveTo" => "move_to",
    "Stop" => "stop",
    "SelectTarget" => "select_target",
    "BasicAttack" => "basic_attack",
    "CastAbility" => "cast_ability",
    "Interact" => "interact",
    "LootDecision" => "loot_decision",
    "HirelingOrder" => "hireling_order",
    "move_to" => "move_to",
    "stop" => "stop",
    "select_target" => "select_target",
    "basic_attack" => "basic_attack",
    "cast_ability" => "cast_ability",
    "interact" => "interact",
    "loot_decision" => "loot_decision",
    "hireling_order" => "hireling_order"
  }

  @impl true
  def join("zone:public", payload, socket) when is_map(payload) do
    with :ok <- verify_join_protocol(payload, socket),
         {:ok, character} <- authorized_character(socket),
         party_id <- party_id_for(character.id),
         checkpoint <- Checkpoints.load(character.id),
         {:ok, instance_id} <- World.assign_instance(party_id),
         {:ok, join} <-
           claim_and_join(
             instance_id,
             player_attrs(character, party_id, checkpoint),
             socket
           ) do
      Phoenix.PubSub.subscribe(Grimmorts.PubSub, ZoneServer.topic(instance_id))
      subscribe_party_events(party_id)
      FrameHistory.record(join.snapshot)

      decorated_snapshot = decorate(join.snapshot, join.network_id)
      reconnect = reconnect_payload(payload, instance_id, join.network_id)
      zone_monitor_ref = Process.monitor(join.zone_pid)

      socket =
        socket
        |> assign(:instance_id, instance_id)
        |> assign(:network_id, join.network_id)
        |> assign(:zone_pid, join.zone_pid)
        |> assign(:zone_monitor_ref, zone_monitor_ref)
        |> assign(:zone_recovering?, false)
        |> assign(:zone_recovery_generation, 0)
        |> assign(:character_name, character.name)
        |> assign(:party_id, party_id)
        |> assign(:binary_frames?, payload["binary_frames"] == true)
        |> assign(:rate_window_started, System.monotonic_time(:millisecond))
        |> assign(:rate_count, 0)
        |> assign(:last_snapshot, join.snapshot)
        |> assign(:latest_server_tick, join.snapshot.server_tick)
        |> assign(:last_checkpoint_tick, join.snapshot.server_tick)
        |> assign(:session_claimed?, true)
        |> assign(:pending_events, [])
        |> assign(:coalesced_frames, 0)

      reply = %{
        network_id: join.network_id,
        protocol_version: GameSession.protocol_version(),
        snapshot: decorated_snapshot,
        reconnect: reconnect
      }

      {:ok, reply, socket}
    else
      {:error, reason} -> {:error, %{reason: error_name(reason)}}
    end
  end

  def join("zone:public", _payload, _socket) do
    {:error, %{reason: "invalid_join_payload"}}
  end

  def join("zone:" <> _instance_id, _payload, _socket) do
    {:error, %{reason: "direct_instance_join_forbidden"}}
  end

  @impl true
  def handle_in("command", payload, socket) when is_map(payload) do
    case process_command(payload, socket) do
      {:ok, command, socket} ->
        {:reply,
         {:ok,
          %{
            accepted: true,
            client_seq: command["client_seq"],
            server_tick: socket.assigns.latest_server_tick
          }}, socket}

      {:error, reason, socket} ->
        {:reply, {:error, command_error(reason, payload)}, socket}
    end
  end

  def handle_in("command", _payload, socket) do
    {:reply, {:error, %{reason: "invalid_command"}}, socket}
  end

  def handle_in("command_binary", {:binary, bytes}, socket) when is_binary(bytes) do
    handle_binary_command(bytes, socket)
  end

  def handle_in("command_binary", bytes, socket) when is_binary(bytes) do
    handle_binary_command(bytes, socket)
  end

  def handle_in("command_binary", _payload, socket) do
    {:reply, {:error, %{reason: "invalid_binary_command"}}, socket}
  end

  @impl true
  def handle_info(
        {:zone_snapshot, instance_id, snapshot},
        %{assigns: %{instance_id: instance_id}} = socket
      ) do
    handle_info({:zone_snapshot, snapshot}, socket)
  end

  def handle_info({:zone_snapshot, _stale_instance_id, _snapshot}, socket) do
    {:noreply, socket}
  end

  def handle_info(
        {:zone_snapshot, _snapshot},
        %{assigns: %{zone_recovering?: true}} = socket
      ) do
    {:noreply, socket}
  end

  def handle_info(
        {:zone_snapshot, %{server_tick: server_tick}},
        %{assigns: %{latest_server_tick: latest_server_tick}} = socket
      )
      when server_tick <= latest_server_tick do
    {:noreply, socket}
  end

  def handle_info({:zone_snapshot, snapshot}, socket) do
    {latest_snapshot, coalesced_count} =
      coalesce_snapshots(snapshot, 0, socket.assigns.instance_id)

    latest_snapshot =
      Map.update!(
        latest_snapshot,
        :events,
        &((socket.assigns.pending_events ++ &1)
          |> Enum.take(-200))
      )

    socket = maybe_schedule_checkpoint(socket, latest_snapshot)

    if slow_transport?(socket) do
      {:noreply,
       socket
       |> assign(:pending_events, latest_snapshot.events)
       |> assign(
         :coalesced_frames,
         socket.assigns.coalesced_frames + coalesced_count + 1
       )}
    else
      previous = decorate(socket.assigns.last_snapshot, socket.assigns.network_id)
      current = decorate(latest_snapshot, socket.assigns.network_id)

      delta =
        state_delta(
          previous,
          current,
          GameSession.last_sequence(socket.assigns.game_session_id)
        )

      push_state(socket, delta)

      {:noreply,
       socket
       |> assign(:last_snapshot, latest_snapshot)
       |> assign(:latest_server_tick, latest_snapshot.server_tick)
       |> assign(:pending_events, [])
       |> assign(
         :coalesced_frames,
         socket.assigns.coalesced_frames + coalesced_count
       )}
    end
  end

  def handle_info({:game_session_replaced, _replacement_session_id}, socket) do
    push(socket, "session_replaced", %{reason: "new_gameplay_session"})
    {:stop, :normal, socket}
  end

  def handle_info({:DOWN, reference, :process, zone_pid, reason}, socket) do
    if reference == socket.assigns[:zone_monitor_ref] and
         zone_pid == socket.assigns[:zone_pid] do
      generation = socket.assigns.zone_recovery_generation + 1

      Logger.warning("authoritative zone stopped; recovering active channel",
        character_id: socket.assigns.character_id,
        instance_id: socket.assigns.instance_id,
        reason: inspect(reason)
      )

      push(socket, "zone_transfer", %{
        status: "recovering",
        reason: "zone_restart",
        instance_id: socket.assigns.instance_id
      })

      schedule_zone_recovery(
        socket.assigns.instance_id,
        generation,
        0,
        @zone_recovery_initial_delay_ms
      )

      {:noreply,
       socket
       |> assign(:zone_pid, nil)
       |> assign(:zone_monitor_ref, nil)
       |> assign(:zone_recovering?, true)
       |> assign(:zone_recovery_generation, generation)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(
        {:recover_zone, instance_id, generation, attempt},
        socket
      ) do
    if socket.assigns.zone_recovering? and
         instance_id == socket.assigns.instance_id and
         generation == socket.assigns.zone_recovery_generation do
      recover_zone(socket, generation, attempt)
    else
      {:noreply, socket}
    end
  end

  def handle_info(:party_membership_changed, socket) do
    previous_party_id = socket.assigns.party_id
    current_party_id = party_id_for(socket.assigns.character_id)

    socket =
      if previous_party_id != current_party_id do
        refresh_party_subscription(previous_party_id, current_party_id)

        if previous_party_id do
          World.request_party_hireling_sync(previous_party_id)
        end

        socket =
          socket
          |> assign(:party_id, current_party_id)
          |> maybe_transfer_to_party_instance(current_party_id)

        if current_party_id do
          World.sync_party_hirelings(current_party_id, socket.assigns.character_id)
        end

        push(socket, "group_update", %{
          status: "membership_changed",
          party_id: current_party_id
        })

        socket
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info({:party_roster_changed, event, party_id}, socket)
      when party_id == socket.assigns.party_id do
    push(socket, "group_update", %{
      kind: "party_roster",
      status: Atom.to_string(event),
      party_id: party_id
    })

    {:noreply, socket}
  end

  def handle_info({:loot_offer, payload}, socket) when is_map(payload) do
    push(socket, "loot_offer", payload)
    {:noreply, socket}
  end

  def handle_info({:party_invite, payload}, socket) when is_map(payload) do
    push(socket, "group_update", payload)
    {:noreply, socket}
  end

  def handle_info({:hireling_billing, event, contract}, socket) do
    push(socket, "group_update", %{
      kind: "hireling_billing",
      status: Atom.to_string(event),
      party_id: contract.party_id,
      contract_id: contract.id,
      periodic_fee: contract.periodic_fee,
      next_charge_at: contract.next_charge_at,
      dismiss_at: contract.dismiss_at
    })

    {:noreply, socket}
  end

  def handle_info({:hireling_contract, event, contract}, socket) do
    push(socket, "group_update", %{
      kind: "hireling_contract",
      status: Atom.to_string(event),
      party_id: contract.party_id,
      contract_id: contract.id
    })

    {:noreply, socket}
  end

  def handle_info({:zone_left, network_id}, socket)
      when network_id == socket.assigns.network_id,
      do: {:stop, :normal, socket}

  def handle_info({:zone_left, _stale_network_id}, socket), do: {:noreply, socket}

  @impl true
  def terminate(_reason, socket) do
    instance_id = socket.assigns[:instance_id]
    network_id = socket.assigns[:network_id]

    if instance_id && network_id && channel_checkpoints_enabled?() do
      status =
        if SessionRegistry.owner?(
             socket.assigns.character_id,
             socket.assigns.game_session_id,
             self()
           ),
           do: "offline",
           else: "active"

      persist_checkpoint(socket, socket.assigns[:last_snapshot], status)
    end

    if instance_id && network_id && !socket.assigns[:zone_recovering?] do
      safe_zone_leave(instance_id, network_id)
    end

    if socket.assigns[:zone_monitor_ref] do
      Process.demonitor(socket.assigns.zone_monitor_ref, [:flush])
    end

    if socket.assigns[:session_claimed?] do
      SessionRegistry.release(
        socket.assigns.character_id,
        socket.assigns.game_session_id,
        self()
      )
    end

    :ok
  end

  defp handle_binary_command(bytes, socket) do
    with {:ok, payload} <- Codec.decode_command(bytes),
         {:ok, command, socket} <- process_command(payload, socket) do
      push(socket, "command_result", %{
        accepted: true,
        client_seq: command["client_seq"],
        server_tick: socket.assigns.latest_server_tick
      })

      {:noreply, socket}
    else
      {:error, reason, socket} ->
        {:reply, {:error, command_error(reason, %{})}, socket}

      {:error, _decode_reason} ->
        {:reply, {:error, %{reason: "invalid_binary_command"}}, socket}
    end
  end

  defp process_command(_payload, %{assigns: %{zone_recovering?: true}} = socket) do
    {:error, :zone_recovering, socket}
  end

  defp process_command(payload, socket) do
    case allow_command(socket) do
      {:ok, rated_socket} ->
        with {:ok, command} <-
               normalize_command(payload, rated_socket.assigns.latest_server_tick),
             :ok <- verify_command_protocol(command, rated_socket),
             :ok <- verify_server_tick(command, rated_socket),
             :ok <-
               GameSession.accept_sequence(
                 rated_socket.assigns.game_session_id,
                 command["client_seq"]
               ),
             :ok <-
               World.command(
                 rated_socket.assigns.instance_id,
                 rated_socket.assigns.network_id,
                 command
               ) do
          {:ok, command, rated_socket}
        else
          {:error, reason} -> {:error, reason, rated_socket}
        end

      {:error, reason, rated_socket} ->
        {:error, reason, rated_socket}
    end
  end

  defp normalize_command(payload, latest_server_tick) do
    type = Map.get(@command_types, payload["type"])
    client_seq = payload["client_seq"]

    server_tick =
      case payload["server_tick"] do
        nil -> latest_server_tick
        value -> value
      end

    protocol_version =
      case payload["protocol_version"] do
        nil -> GameSession.protocol_version()
        value -> value
      end

    with true <- is_binary(type),
         true <- is_integer(client_seq) and client_seq > 0,
         true <- is_integer(server_tick) and server_tick >= 0,
         true <- is_integer(protocol_version) and protocol_version > 0 do
      {:ok,
       %{
         "type" => type,
         "client_seq" => client_seq,
         "server_tick" => server_tick,
         "protocol_version" => protocol_version,
         "payload" => command_payload(payload)
       }}
    else
      _ -> {:error, :invalid_command}
    end
  end

  defp command_payload(payload) do
    nested =
      case payload["payload"] do
        value when is_map(value) -> value
        _other -> %{}
      end

    %{
      "target_id" =>
        integer(Map.get(nested, "target_id") || payload["target_id"] || payload["entity_id"]),
      "x" => integer(Map.get(nested, "x") || payload["x"]),
      "z" => integer(Map.get(nested, "z") || payload["z"]),
      "ability_id" =>
        string(Map.get(nested, "ability_id") || payload["ability_id"] || payload["ability"]),
      "option" =>
        string(
          Map.get(nested, "option") || payload["option"] || payload["decision"] ||
            payload["order"]
        ),
      "anchor" => string(Map.get(nested, "anchor") || payload["anchor"]),
      "loot_id" => string(Map.get(nested, "loot_id") || payload["loot_id"]),
      "hireling_id" => string(Map.get(nested, "hireling_id") || payload["hireling_id"])
    }
  end

  defp verify_join_protocol(payload, socket) do
    if payload["protocol_version"] == socket.assigns.protocol_version do
      :ok
    else
      {:error, :protocol_version_mismatch}
    end
  end

  defp verify_command_protocol(command, socket) do
    if command["protocol_version"] == socket.assigns.protocol_version do
      :ok
    else
      {:error, :protocol_version_mismatch}
    end
  end

  defp verify_server_tick(command, socket) do
    latest_server_tick = socket.assigns.latest_server_tick

    cond do
      command["server_tick"] > latest_server_tick ->
        {:error, :future_server_tick}

      command["server_tick"] < max(latest_server_tick - 100, 0) ->
        {:error, :stale_server_tick}

      true ->
        :ok
    end
  end

  defp authorized_character(socket) do
    query =
      from character in Character,
        where:
          character.id == ^socket.assigns.character_id and
            character.user_id == ^socket.assigns.user_id and
            not is_nil(character.selected_at)

    case Repo.one(query) do
      %Character{} = character -> {:ok, character}
      nil -> {:error, :character_not_authorized}
    end
  end

  defp party_id_for(character_id) do
    from(member in PartyMember,
      join: party in Party,
      on: party.id == member.party_id,
      where: member.character_id == ^character_id and party.status == "active",
      select: party.id,
      limit: 1
    )
    |> Repo.one()
  end

  defp subscribe_party_events(nil), do: :ok

  defp subscribe_party_events(party_id) do
    Phoenix.PubSub.subscribe(Grimmorts.PubSub, "groups:party:#{party_id}")
  end

  defp unsubscribe_party_events(nil), do: :ok

  defp unsubscribe_party_events(party_id) do
    Phoenix.PubSub.unsubscribe(Grimmorts.PubSub, "groups:party:#{party_id}")
  end

  defp claim_and_join(instance_id, attrs, socket) do
    with :ok <-
           SessionRegistry.claim(
             socket.assigns.character_id,
             socket.assigns.game_session_id,
             self()
           ) do
      case World.join(instance_id, attrs, self()) do
        {:ok, _join} = success ->
          success

        {:error, _reason} = error ->
          SessionRegistry.release(
            socket.assigns.character_id,
            socket.assigns.game_session_id,
            self()
          )

          error
      end
    end
  end

  defp recover_zone(socket, generation, attempt) do
    with {:ok, character} <- authorized_character(socket),
         party_id <- party_id_for(character.id),
         :ok <-
           SessionRegistry.claim(
             socket.assigns.character_id,
             socket.assigns.game_session_id,
             self()
           ),
         attrs <- recovery_player_attrs(character, party_id, socket),
         {:ok, join} <- safe_zone_join(socket.assigns.instance_id, attrs) do
      zone_monitor_ref = Process.monitor(join.zone_pid)
      FrameHistory.record(join.snapshot)
      refresh_party_subscription(socket.assigns.party_id, party_id)

      push(socket, "zone_transfer", %{
        status: "recovered",
        reason: "zone_restart",
        instance_id: socket.assigns.instance_id,
        network_id: join.network_id,
        server_tick: join.snapshot.server_tick
      })

      push_full_snapshot(socket, join.snapshot, join.network_id)

      {:noreply,
       socket
       |> assign(:network_id, join.network_id)
       |> assign(:zone_pid, join.zone_pid)
       |> assign(:zone_monitor_ref, zone_monitor_ref)
       |> assign(:zone_recovering?, false)
       |> assign(:party_id, party_id)
       |> assign(:last_snapshot, join.snapshot)
       |> assign(:latest_server_tick, join.snapshot.server_tick)
       |> assign(:last_checkpoint_tick, join.snapshot.server_tick)
       |> assign(:pending_events, [])
       |> assign(:coalesced_frames, 0)}
    else
      {:error, :character_not_authorized} ->
        push(socket, "zone_transfer", %{
          status: "failed",
          reason: "character_not_authorized",
          instance_id: socket.assigns.instance_id
        })

        {:stop, :normal, socket}

      {:error, :character_session_active} ->
        push(socket, "session_replaced", %{reason: "new_gameplay_session"})
        {:stop, :normal, socket}

      {:error, reason} ->
        next_attempt = attempt + 1
        delay = zone_recovery_delay(next_attempt)

        if attempt == 0 or rem(attempt, 10) == 0 do
          Logger.warning("authoritative zone recovery retry scheduled",
            character_id: socket.assigns.character_id,
            instance_id: socket.assigns.instance_id,
            attempt: next_attempt,
            delay_ms: delay,
            reason: inspect(reason)
          )
        end

        schedule_zone_recovery(
          socket.assigns.instance_id,
          generation,
          next_attempt,
          delay
        )

        {:noreply, socket}
    end
  end

  defp recovery_player_attrs(character, party_id, socket) do
    character
    |> player_attrs(party_id, %{})
    |> merge_recovery_entity(
      checkpoint_entity(socket.assigns.last_snapshot, socket.assigns.network_id)
    )
  end

  defp maybe_transfer_to_party_instance(socket, nil), do: socket

  defp maybe_transfer_to_party_instance(
         %{assigns: %{zone_recovering?: true}} = socket,
         _party_id
       ),
       do: socket

  defp maybe_transfer_to_party_instance(socket, party_id) do
    case safe_party_instance(party_id) do
      {:ok, instance_id} when instance_id == socket.assigns.instance_id ->
        socket

      {:ok, instance_id} ->
        transfer_to_party_instance(socket, party_id, instance_id)

      {:error, reason} ->
        push(socket, "group_update", %{
          status: "party_handoff_failed",
          party_id: party_id,
          reason: error_name(reason)
        })

        socket
    end
  end

  defp transfer_to_party_instance(socket, party_id, instance_id) do
    with {:ok, character} <- authorized_character(socket),
         {:ok, handoff} <-
           safe_character_handoff(
             socket.assigns.instance_id,
             socket.assigns.character_id
           ),
         attrs <-
           character
           |> player_attrs(party_id, %{})
           |> merge_recovery_entity(handoff),
         {:ok, join} <- safe_zone_join(instance_id, attrs) do
      previous_instance_id = socket.assigns.instance_id
      previous_network_id = socket.assigns.network_id
      previous_monitor_ref = socket.assigns.zone_monitor_ref
      zone_monitor_ref = Process.monitor(join.zone_pid)

      Phoenix.PubSub.unsubscribe(
        Grimmorts.PubSub,
        ZoneServer.topic(previous_instance_id)
      )

      Phoenix.PubSub.subscribe(Grimmorts.PubSub, ZoneServer.topic(instance_id))

      if previous_monitor_ref do
        Process.demonitor(previous_monitor_ref, [:flush])
      end

      FrameHistory.record(join.snapshot)

      next_socket =
        socket
        |> assign(:instance_id, instance_id)
        |> assign(:network_id, join.network_id)
        |> assign(:zone_pid, join.zone_pid)
        |> assign(:zone_monitor_ref, zone_monitor_ref)
        |> assign(:last_snapshot, join.snapshot)
        |> assign(:latest_server_tick, join.snapshot.server_tick)
        |> assign(:last_checkpoint_tick, join.snapshot.server_tick)
        |> assign(:pending_events, [])
        |> assign(:coalesced_frames, 0)

      persist_checkpoint(next_socket, join.snapshot, "active")
      safe_transfer_leave(previous_instance_id, previous_network_id)

      push(next_socket, "zone_transfer", %{
        status: "transferred",
        reason: "party_co_location",
        instance_id: instance_id,
        network_id: join.network_id,
        server_tick: join.snapshot.server_tick
      })

      push_full_snapshot(next_socket, join.snapshot, join.network_id)
      next_socket
    else
      {:error, reason} ->
        Logger.warning("party instance handoff failed",
          character_id: socket.assigns.character_id,
          party_id: party_id,
          target_instance_id: instance_id,
          reason: inspect(reason)
        )

        push(socket, "group_update", %{
          status: "party_handoff_failed",
          party_id: party_id,
          reason: error_name(reason)
        })

        socket

      :error ->
        push(socket, "group_update", %{
          status: "party_handoff_failed",
          party_id: party_id,
          reason: "character_not_active"
        })

        socket
    end
  end

  defp merge_recovery_entity(attrs, nil), do: attrs

  defp merge_recovery_entity(attrs, entity) do
    attrs
    |> Map.put(:position, %{x: entity.x, z: entity.z})
    |> copy_recovery_value(:hp, entity, :hp)
    |> copy_recovery_value(:resource, entity, :resource)
    |> copy_recovery_value(:xp, entity, :xp)
    |> copy_recovery_value(:xp_debt, entity, :xp_debt)
    |> copy_recovery_value(:dead, entity, :dead)
    |> copy_recovery_value(:spirit, entity, :spirit)
    |> copy_recovery_value(:cooldowns, entity, :cooldowns)
    |> copy_recovery_value(:statuses, entity, :status_expires_at)
    |> copy_recovery_value(:next_attack_tick, entity, :next_attack_tick)
    |> copy_recovery_value(:last_combat_tick, entity, :last_combat_tick)
    |> copy_recovery_value(:last_regen_tick, entity, :last_regen_tick)
    |> copy_recovery_value(:resting, entity, :resting)
    |> copy_recovery_value(:discovered_areas, entity, :discovered_areas)
    |> copy_recovery_value(:quest_objectives, entity, :quest_objectives)
    |> copy_recovery_value(:unlocked_anchors, entity, :unlocked_anchors)
    |> copy_recovery_value(:recovery_corpse, entity, :corpse)
  end

  defp copy_recovery_value(attrs, target_key, entity, source_key) do
    case Map.fetch(entity, source_key) do
      {:ok, value} when not is_nil(value) -> Map.put(attrs, target_key, value)
      _missing -> attrs
    end
  end

  defp safe_zone_join(instance_id, attrs) do
    World.join(instance_id, attrs, self())
  catch
    :exit, _reason -> {:error, :zone_unavailable}
  end

  defp safe_party_instance(party_id) do
    World.assign_instance(party_id)
  catch
    :exit, _reason -> {:error, :zone_unavailable}
  end

  defp safe_character_handoff(instance_id, character_id) do
    World.character_handoff(instance_id, character_id)
  catch
    :exit, _reason -> {:error, :zone_unavailable}
  end

  defp safe_zone_leave(instance_id, network_id) do
    World.leave(instance_id, network_id)
  catch
    :exit, _reason -> :ok
  end

  defp safe_transfer_leave(instance_id, network_id) do
    World.transfer_leave(instance_id, network_id)
  catch
    :exit, _reason -> :ok
  end

  defp refresh_party_subscription(previous_party_id, current_party_id)
       when previous_party_id == current_party_id,
       do: :ok

  defp refresh_party_subscription(previous_party_id, current_party_id) do
    unsubscribe_party_events(previous_party_id)
    subscribe_party_events(current_party_id)
  end

  defp schedule_zone_recovery(instance_id, generation, attempt, delay) do
    Process.send_after(
      self(),
      {:recover_zone, instance_id, generation, attempt},
      delay
    )
  end

  defp zone_recovery_delay(attempt) do
    multiplier = Bitwise.bsl(1, min(attempt, 7))
    min(@zone_recovery_initial_delay_ms * multiplier, @zone_recovery_max_delay_ms)
  end

  defp push_full_snapshot(socket, snapshot, network_id) do
    decorated_snapshot =
      snapshot
      |> decorate(network_id)
      |> Map.put(:full_snapshot, true)
      |> Map.put(
        :acknowledged_client_seq,
        GameSession.last_sequence(socket.assigns.game_session_id)
      )

    if socket.assigns.binary_frames? do
      bytes =
        Codec.encode_snapshot(decorated_snapshot,
          full_snapshot: true,
          acknowledged_client_seq: decorated_snapshot.acknowledged_client_seq,
          removed_entity_ids: []
        )

      push(socket, "state_binary", {:binary, bytes})
    else
      push(socket, "full_snapshot", decorated_snapshot)
    end
  end

  defp player_attrs(character, party_id, checkpoint) do
    attrs = %{
      durable_id: character.id,
      name: character.name,
      class_id: character.class_key,
      level: character.level,
      group_id: party_id,
      xp: character.experience,
      xp_debt: character.experience_debt,
      unlocked_anchors: character.unlocked_anchors,
      hp: checkpoint_integer(checkpoint, "hp"),
      resource: checkpoint_integer(checkpoint, "resource"),
      spirit: checkpoint_boolean(checkpoint, "spirit"),
      recovery_corpse: checkpoint_map(checkpoint, "corpse")
    }

    if character.position_x == 0 and character.position_z == 0 do
      attrs
    else
      Map.put(attrs, :position, %{
        x: character.position_x,
        z: character.position_z
      })
    end
  end

  defp maybe_schedule_checkpoint(socket, snapshot) do
    if channel_checkpoints_enabled?() do
      cond do
        valuable_checkpoint?(snapshot, socket.assigns.network_id) ->
          persist_checkpoint(socket, snapshot, "active")
          assign(socket, :last_checkpoint_tick, snapshot.server_tick)

        snapshot.server_tick - socket.assigns.last_checkpoint_tick >=
            @checkpoint_every_ticks ->
          schedule_checkpoint(socket, snapshot, "active")
          assign(socket, :last_checkpoint_tick, snapshot.server_tick)

        true ->
          socket
      end
    else
      socket
    end
  end

  defp schedule_checkpoint(socket, snapshot, status) do
    case checkpoint_entity(snapshot, socket.assigns.network_id) do
      nil ->
        :ok

      entity ->
        Task.Supervisor.start_child(Grimmorts.Realtime.TaskSupervisor, fn ->
          persist_checkpoint_data(
            socket.assigns.character_id,
            snapshot.zone_id,
            socket.assigns.instance_id,
            entity,
            status
          )
        end)
    end
  end

  defp persist_checkpoint(socket, snapshot, status) when is_map(snapshot) do
    case checkpoint_entity(snapshot, socket.assigns.network_id) do
      nil ->
        :ok

      entity ->
        persist_checkpoint_data(
          socket.assigns.character_id,
          snapshot.zone_id,
          socket.assigns.instance_id,
          entity,
          status
        )
    end
  end

  defp persist_checkpoint(_socket, _snapshot, _status), do: :ok

  defp channel_checkpoints_enabled? do
    Application.get_env(:grimmorts, :channel_checkpoints_enabled, true)
  end

  defp persist_checkpoint_data(character_id, zone_id, instance_id, entity, status) do
    case Checkpoints.persist(character_id, zone_id, instance_id, entity, status) do
      {:ok, _checkpoint} ->
        :ok

      {:error, :stale_checkpoint} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "character checkpoint failed",
          character_id: character_id,
          reason: inspect(reason)
        )
    end
  end

  defp checkpoint_entity(snapshot, network_id) do
    case Enum.find(snapshot.entities, &(&1.id == network_id)) do
      nil ->
        nil

      entity ->
        corpse =
          Enum.find(snapshot.entities, fn candidate ->
            candidate.kind == :corpse and candidate.corpse_owner_id == network_id
          end)

        entity
        |> Map.put(:server_tick, snapshot.server_tick)
        |> Map.put(:corpse, checkpoint_corpse(corpse, snapshot.server_tick))
    end
  end

  defp checkpoint_integer(checkpoint, key) do
    atom_key = if key == "hp", do: :hp, else: :resource

    case Map.get(checkpoint, key) || Map.get(checkpoint, atom_key) do
      value when is_integer(value) -> value
      _value -> nil
    end
  end

  defp checkpoint_boolean(checkpoint, key) do
    atom_key = if key == "spirit", do: :spirit, else: nil

    case Map.get(checkpoint, key) || (atom_key && Map.get(checkpoint, atom_key)) do
      value when is_boolean(value) -> value
      _value -> false
    end
  end

  defp checkpoint_map(checkpoint, key) do
    atom_key = if key == "corpse", do: :corpse, else: nil

    case Map.get(checkpoint, key) || (atom_key && Map.get(checkpoint, atom_key)) do
      value when is_map(value) -> value
      _value -> nil
    end
  end

  defp checkpoint_corpse(nil, _server_tick), do: nil

  defp checkpoint_corpse(corpse, server_tick) do
    %{
      x: corpse.x,
      z: corpse.z,
      remaining_ticks:
        if(is_integer(corpse.corpse_move_tick),
          do: max(corpse.corpse_move_tick - server_tick, 0),
          else: nil
        )
    }
  end

  defp valuable_checkpoint?(snapshot, network_id) do
    Enum.any?(snapshot.events, fn event ->
      type = event[:type] || event["type"]

      case type do
        "death" -> (event[:entity_id] || event["entity_id"]) == network_id
        "corpse_recovered" -> (event[:actor_id] || event["actor_id"]) == network_id
        "resurrected" -> (event[:target_id] || event["target_id"]) == network_id
        "corpse_moved_to_shrine" -> (event[:owner_id] || event["owner_id"]) == network_id
        _type -> false
      end
    end)
  end

  defp reconnect_payload(payload, instance_id, viewer_id) do
    case payload["last_server_tick"] do
      server_tick when is_integer(server_tick) and server_tick >= 0 ->
        case FrameHistory.since(instance_id, server_tick) do
          {:ok, frames} ->
            %{
              mode: "resume",
              from_tick: server_tick,
              frames: Enum.map(frames, &decorate(&1, viewer_id))
            }

          :miss ->
            %{mode: "full_snapshot", from_tick: server_tick, frames: []}
        end

      _other ->
        %{mode: "full_snapshot", frames: []}
    end
  end

  defp allow_command(socket) do
    now = System.monotonic_time(:millisecond)
    window_started = socket.assigns.rate_window_started

    cond do
      now - window_started >= 1_000 ->
        {:ok,
         socket
         |> assign(:rate_window_started, now)
         |> assign(:rate_count, 1)}

      socket.assigns.rate_count < @commands_per_second ->
        {:ok, assign(socket, :rate_count, socket.assigns.rate_count + 1)}

      true ->
        {:error, :rate_limited, socket}
    end
  end

  defp push_state(socket, delta) do
    if socket.assigns.binary_frames? do
      bytes =
        Codec.encode_snapshot(delta,
          full_snapshot: false,
          baseline_tick: delta.baseline_tick,
          acknowledged_client_seq: delta.acknowledged_client_seq,
          removed_entity_ids: delta.removed_entity_ids
        )

      push(socket, "state_binary", {:binary, bytes})
    else
      push(socket, "state_delta", delta)
    end
  end

  defp state_delta(previous, current, acknowledged_client_seq) do
    previous_entities = Map.new(previous.entities, &{&1.id, &1})
    current_entities = Map.new(current.entities, &{&1.id, &1})

    changed_entities =
      current.entities
      |> Enum.filter(fn entity -> Map.get(previous_entities, entity.id) != entity end)

    removed_entity_ids =
      previous_entities
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(current_entities, &1))

    current
    |> Map.put(:entities, changed_entities)
    |> Map.put(:removed_entity_ids, removed_entity_ids)
    |> Map.put(:baseline_tick, previous.server_tick)
    |> Map.put(:acknowledged_client_seq, acknowledged_client_seq)
    |> Map.put(:full_snapshot, false)
  end

  defp coalesce_snapshots(snapshot, count, instance_id) do
    receive do
      {:zone_snapshot, ^instance_id, next_snapshot} ->
        coalesce_next_snapshot(snapshot, next_snapshot, count, instance_id)

      {:zone_snapshot, _stale_instance_id, _stale_snapshot} ->
        coalesce_snapshots(snapshot, count, instance_id)

      {:zone_snapshot, next_snapshot} ->
        coalesce_next_snapshot(snapshot, next_snapshot, count, instance_id)
    after
      0 -> {snapshot, count}
    end
  end

  defp coalesce_next_snapshot(snapshot, next_snapshot, count, instance_id) do
    if next_snapshot.server_tick > snapshot.server_tick do
      combined_events =
        Map.get(snapshot, :events, []) ++ Map.get(next_snapshot, :events, [])

      coalesce_snapshots(
        Map.put(next_snapshot, :events, combined_events),
        count + 1,
        instance_id
      )
    else
      coalesce_snapshots(snapshot, count + 1, instance_id)
    end
  end

  defp slow_transport?(socket) do
    case Map.get(socket, :transport_pid) do
      pid when is_pid(pid) ->
        case Process.info(pid, :message_queue_len) do
          {:message_queue_len, length} -> length > @slow_transport_queue
          nil -> false
        end

      _other ->
        false
    end
  end

  defp decorate(snapshot, viewer_id) do
    viewer = Enum.find(snapshot.entities, &(&1.id == viewer_id))

    entities =
      snapshot.entities
      |> Enum.filter(&visible_to?(&1, viewer))
      |> Enum.map(&decorate_entity(&1, viewer))

    %{snapshot | entities: entities}
  end

  defp decorate_entity(%{kind: :npc} = entity, viewer) when is_map(viewer) do
    Map.put(
      entity,
      :con_color,
      Con.color(viewer.level, entity.level, entity.ultra_rare)
    )
  end

  defp decorate_entity(entity, _viewer), do: entity

  defp visible_to?(_entity, nil), do: false
  defp visible_to?(%{id: id}, %{id: id}), do: true

  defp visible_to?(
         %{kind: kind, group_id: group_id},
         %{group_id: group_id}
       )
       when kind in [:player, :hireling] and not is_nil(group_id),
       do: true

  defp visible_to?(%{kind: :corpse}, _viewer), do: true

  defp visible_to?(%{kind: :npc, interaction_id: interaction_id}, _viewer)
       when is_binary(interaction_id),
       do: true

  defp visible_to?(%{kind: :anchor, anchor_id: anchor_id}, viewer) do
    anchor_id in Map.get(viewer, :unlocked_anchors, [])
  end

  defp visible_to?(entity, viewer) do
    dx = entity.x - viewer.x
    dz = entity.z - viewer.z
    dx * dx + dz * dz <= @interest_radius * @interest_radius
  end

  defp command_error(reason, payload) do
    %{
      accepted: false,
      reason: error_name(reason),
      client_seq: payload["client_seq"]
    }
  end

  defp error_name(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp error_name(reason) when is_binary(reason), do: reason
  defp error_name(_reason), do: "request_failed"

  defp integer(value) when is_integer(value), do: value
  defp integer(value) when is_float(value), do: round(value)

  defp integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} -> parsed
      _other -> nil
    end
  end

  defp integer(_value), do: nil
  defp string(value) when is_binary(value), do: value
  defp string(_value), do: nil
end
