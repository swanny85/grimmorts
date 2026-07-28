defmodule Grimmorts.World.ZoneServer do
  @moduledoc """
  Owns one public zone instance and advances it on an absolute 20 Hz deadline.
  """

  use GenServer

  alias Grimmorts.Groups
  alias Grimmorts.Groups.RecruiterCatalog
  alias Grimmorts.Quests
  alias Grimmorts.Realtime.FrameHistory
  alias Grimmorts.Rewards
  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Entity
  alias Grimmorts.Simulation.Geometry
  alias Grimmorts.World.AnchorUnlocks
  alias Grimmorts.World.Leases
  alias Grimmorts.World.StarterZone

  @tick_ms 50
  @snapshot_every 2
  @restart_tick_gap 2
  @max_players 60
  @lease_renew_ms 3_000
  @hireling_id_base 2_000_000_000
  @hireling_id_range 1_000_000_000

  def start_link(opts) do
    instance_id = Keyword.fetch!(opts, :instance_id)
    GenServer.start_link(__MODULE__, opts, name: via(instance_id))
  end

  @spec join(String.t(), map(), pid()) :: {:ok, map()} | {:error, atom()}
  def join(instance_id, player_attrs, channel_pid) do
    GenServer.call(via(instance_id), {:join, player_attrs, channel_pid})
  end

  @spec leave(String.t(), non_neg_integer()) :: :ok
  def leave(instance_id, network_id) do
    GenServer.cast(via(instance_id), {:leave, network_id})
  end

  @doc false
  @spec transfer_leave(String.t(), non_neg_integer()) :: :ok
  def transfer_leave(instance_id, network_id) do
    GenServer.cast(via(instance_id), {:transfer_leave, network_id})
  end

  @spec command(String.t(), non_neg_integer(), map()) :: :ok | {:error, atom()}
  def command(instance_id, network_id, params) do
    GenServer.call(via(instance_id), {:command, network_id, params})
  end

  @spec snapshot(String.t()) :: map()
  def snapshot(instance_id), do: GenServer.call(via(instance_id), :snapshot)

  @spec player_count(String.t()) :: non_neg_integer()
  def player_count(instance_id), do: GenServer.call(via(instance_id), :player_count)

  @spec sync_character_progress(String.t(), [map()]) :: :ok
  def sync_character_progress(instance_id, progress) when is_list(progress) do
    GenServer.cast(via(instance_id), {:sync_character_progress, progress})
  end

  @spec sync_character_anchors(String.t(), [map()]) :: :ok
  def sync_character_anchors(instance_id, anchors) when is_list(anchors) do
    GenServer.cast(via(instance_id), {:sync_character_anchors, anchors})
  end

  @doc false
  def character_entity(instance_id, durable_id) when is_binary(durable_id) do
    GenServer.call(via(instance_id), {:character_entity, durable_id})
  end

  @doc false
  def character_handoff(instance_id, durable_id) when is_binary(durable_id) do
    GenServer.call(via(instance_id), {:character_handoff, durable_id})
  end

  @doc false
  def sync_party_hirelings(instance_id, party_id) when is_binary(party_id) do
    GenServer.call(via(instance_id), {:sync_party_hirelings, party_id})
  end

  @doc false
  def request_party_hireling_sync(instance_id, party_id) when is_binary(party_id) do
    GenServer.cast(via(instance_id), {:sync_party_hirelings, party_id})
  end

  @doc false
  def hireling_entity_ids(instance_id, party_id) when is_binary(party_id) do
    GenServer.call(via(instance_id), {:hireling_entity_ids, party_id})
  end

  @doc false
  def loot_claim_qualification(instance_id, durable_id, target)
      when is_binary(durable_id) and is_map(target) do
    GenServer.call(via(instance_id), {:loot_claim_qualification, durable_id, target})
  end

  def via(instance_id) do
    {:via, Registry, {Grimmorts.World.ZoneRegistry, instance_id}}
  end

  @impl true
  def init(opts) do
    instance_id = Keyword.fetch!(opts, :instance_id)
    now = System.monotonic_time(:millisecond)
    owner_node = Atom.to_string(node())

    case acquire_lease(instance_id, owner_node) do
      {:ok, lease} ->
        simulation =
          instance_id
          |> StarterZone.build()
          |> continue_server_tick(instance_id)

        {:ok,
         %{
           instance_id: instance_id,
           simulation: simulation,
           channels: %{},
           monitors: %{},
           hireling_entities: %{},
           grace_contracts: %{},
           next_deadline: now + @tick_ms,
           lease: lease
         }, {:continue, :schedule_tick}}

      {:error, reason} ->
        {:stop, {:lease_unavailable, reason}}
    end
  end

  @impl true
  def handle_continue(:schedule_tick, state) do
    schedule_tick(state.next_deadline)
    schedule_lease_renewal(state.lease)
    {:noreply, state}
  end

  @impl true
  def handle_call({:join, attrs, channel_pid}, _from, state) do
    if map_size(state.channels) >= @max_players do
      {:reply, {:error, :zone_full}, state}
    else
      network_id = next_network_id(state.simulation)
      entity = StarterZone.player(network_id, attrs)
      reference = Process.monitor(channel_pid)

      simulation =
        state.simulation
        |> Simulation.add_entity(entity)
        |> maybe_restore_corpse(entity, attrs)

      next_state =
        %{
          state
          | simulation: simulation,
            channels: Map.put(state.channels, network_id, channel_pid),
            monitors: Map.put(state.monitors, reference, network_id)
        }
        |> reconcile_party_hirelings(entity.group_id)
        |> resolve_ready_grace_contracts()

      reply = %{
        network_id: network_id,
        snapshot: Simulation.snapshot(next_state.simulation),
        max_players: @max_players,
        zone_pid: self()
      }

      {:reply, {:ok, reply}, next_state}
    end
  end

  def handle_call({:command, network_id, params}, _from, state) do
    command_params =
      params
      |> Map.put("actor_id", network_id)
      |> Map.put_new("client_seq", 0)

    case Command.new(command_params) do
      {:ok, command} ->
        {:reply, :ok, %{state | simulation: Simulation.queue(state.simulation, command)}}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:snapshot, _from, state) do
    {:reply, Simulation.snapshot(state.simulation), state}
  end

  def handle_call(:player_count, _from, state) do
    {:reply, map_size(state.channels), state}
  end

  def handle_call({:character_entity, durable_id}, _from, state) do
    result =
      Enum.find_value(state.simulation.entities, :error, fn
        {_network_id, %{kind: :player, durable_id: ^durable_id} = entity} -> {:ok, entity}
        _entity -> false
      end)

    {:reply, result, state}
  end

  def handle_call({:character_handoff, durable_id}, _from, state) do
    result =
      case find_player_entity(state.simulation, durable_id) do
        nil ->
          :error

        entity ->
          corpse =
            Enum.find_value(state.simulation.entities, fn
              {_network_id, %{kind: :corpse, corpse_owner_id: corpse_owner_id} = candidate}
              when corpse_owner_id == entity.id ->
                %{
                  x: candidate.position.x,
                  z: candidate.position.z,
                  remaining_ticks:
                    if(is_integer(candidate.corpse_move_tick),
                      do: max(candidate.corpse_move_tick - state.simulation.tick, 0),
                      else: nil
                    )
                }

              _candidate ->
                nil
            end)

          {:ok, entity |> Entity.public_view() |> Map.put(:corpse, corpse)}
      end

    {:reply, result, state}
  end

  def handle_call({:sync_party_hirelings, party_id}, _from, state) do
    next_state =
      state
      |> reconcile_party_hirelings(party_id)
      |> resolve_ready_grace_contracts()

    {:reply, {:ok, party_hireling_entity_ids(next_state, party_id)}, next_state}
  end

  def handle_call({:hireling_entity_ids, party_id}, _from, state) do
    {:reply, party_hireling_entity_ids(state, party_id), state}
  end

  def handle_call({:loot_claim_qualification, durable_id, target}, _from, state) do
    result =
      case find_player_entity(state.simulation, durable_id) do
        %{dead: false, spirit: false} = entity ->
          {:ok,
           %{
             zone_instance_key: state.instance_id,
             position_x: entity.position.x,
             position_y: 0,
             position_z: entity.position.z,
             line_of_sight?:
               Geometry.line_of_sight?(
                 entity.position,
                 %{x: target.position_x, z: target.position_z},
                 state.simulation.obstacles
               )
           }}

        _entity ->
          {:error, :character_not_active}
      end

    {:reply, result, state}
  end

  @impl true
  def handle_cast({:leave, network_id}, state) do
    {:noreply, remove_player(state, network_id)}
  end

  def handle_cast({:transfer_leave, network_id}, state) do
    {:noreply, remove_player(state, network_id, false)}
  end

  def handle_cast({:sync_character_progress, progress}, state) do
    progress_by_character = Map.new(progress, &{&1.character_id, &1})

    entities =
      Map.new(state.simulation.entities, fn {network_id, entity} ->
        updated =
          case Map.get(progress_by_character, entity.durable_id) do
            nil ->
              entity

            durable ->
              %{
                entity
                | xp: durable.experience,
                  xp_debt: durable.experience_debt,
                  level: durable.level
              }
          end

        {network_id, updated}
      end)

    simulation = %{state.simulation | entities: entities}
    {:noreply, %{state | simulation: simulation}}
  end

  def handle_cast({:sync_character_anchors, anchors}, state) do
    anchors_by_character = Map.new(anchors, &{&1.character_id, &1.unlocked_anchors})

    entities =
      Map.new(state.simulation.entities, fn {network_id, entity} ->
        updated =
          case Map.get(anchors_by_character, entity.durable_id) do
            nil -> entity
            unlocked_anchors -> %{entity | unlocked_anchors: unlocked_anchors}
          end

        {network_id, updated}
      end)

    simulation = %{state.simulation | entities: entities}
    {:noreply, %{state | simulation: simulation}}
  end

  def handle_cast({:sync_party_hirelings, party_id}, state) do
    next_state =
      state
      |> reconcile_party_hirelings(party_id)
      |> resolve_ready_grace_contracts()

    {:noreply, next_state}
  end

  @impl true
  def handle_info(:tick, state) do
    started = System.monotonic_time()
    simulation = Simulation.step(state.simulation)
    state = %{state | simulation: simulation} |> resolve_ready_grace_contracts()
    simulation = state.simulation
    duration = System.monotonic_time() - started

    case Rewards.enqueue_zone_events(state.instance_id, simulation.events) do
      :ok -> :ok
      {:error, reason} -> raise "failed to persist zone reward intent: #{inspect(reason)}"
    end

    case Quests.enqueue_zone_events(state.instance_id, simulation.events) do
      :ok -> :ok
      {:error, reason} -> raise "failed to persist zone quest intent: #{inspect(reason)}"
    end

    case AnchorUnlocks.enqueue_zone_events(state.instance_id, simulation.events) do
      :ok -> :ok
      {:error, reason} -> raise "failed to persist anchor unlock intent: #{inspect(reason)}"
    end

    :telemetry.execute(
      [:grimmorts, :zone, :tick],
      %{
        duration: duration,
        entities: map_size(simulation.entities),
        players: map_size(state.channels)
      },
      %{
        instance_id: state.instance_id,
        tick: simulation.tick
      }
    )

    if rem(simulation.tick, @snapshot_every) == 0 do
      snapshot = Simulation.snapshot(simulation)
      FrameHistory.record(snapshot)

      Phoenix.PubSub.broadcast(
        Grimmorts.PubSub,
        topic(state.instance_id),
        {:zone_snapshot, state.instance_id, snapshot}
      )
    end

    next_deadline = state.next_deadline + @tick_ms
    schedule_tick(next_deadline)

    {:noreply, %{state | simulation: simulation, next_deadline: next_deadline}}
  end

  def handle_info({:DOWN, reference, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, reference) do
      {nil, _monitors} ->
        {:noreply, state}

      {network_id, monitors} ->
        state = %{state | monitors: monitors}
        {:noreply, remove_player(state, network_id)}
    end
  end

  def handle_info(:renew_lease, %{lease: nil} = state), do: {:noreply, state}

  def handle_info(:renew_lease, state) do
    case Leases.renew(
           state.instance_id,
           state.lease.owner_node,
           state.lease.generation
         ) do
      :ok ->
        Process.send_after(self(), :renew_lease, @lease_renew_ms)
        {:noreply, state}

      {:error, :stale_owner} ->
        {:stop, :zone_lease_lost, state}
    end
  end

  @impl true
  def terminate(_reason, %{lease: nil}), do: :ok

  def terminate(_reason, state) do
    Leases.release(state.instance_id, state.lease.owner_node, state.lease.generation)
    :ok
  end

  def topic(instance_id), do: "zone:" <> instance_id

  defp schedule_tick(deadline) do
    delay = max(deadline - System.monotonic_time(:millisecond), 0)
    Process.send_after(self(), :tick, delay)
  end

  defp continue_server_tick(simulation, instance_id) do
    case FrameHistory.latest_tick(instance_id) do
      tick when is_integer(tick) ->
        %{simulation | tick: tick + @restart_tick_gap}

      nil ->
        simulation
    end
  end

  defp acquire_lease(instance_id, owner_node) do
    if Application.get_env(:grimmorts, :zone_leases_enabled, false) do
      case Leases.acquire(instance_id, owner_node) do
        {:ok, lease} ->
          {:ok, %{owner_node: lease.owner_node, generation: lease.generation}}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:ok, nil}
    end
  end

  defp schedule_lease_renewal(nil), do: :ok

  defp schedule_lease_renewal(_lease) do
    Process.send_after(self(), :renew_lease, @lease_renew_ms)
  end

  defp remove_player(state, network_id, notify_channel? \\ true) do
    channel = Map.get(state.channels, network_id)
    departing_entity = Map.get(state.simulation.entities, network_id)

    monitors =
      Enum.reduce(state.monitors, state.monitors, fn {reference, monitored_id}, acc ->
        if monitored_id == network_id do
          Process.demonitor(reference, [:flush])
          Map.delete(acc, reference)
        else
          acc
        end
      end)

    if channel && notify_channel?, do: send(channel, {:zone_left, network_id})

    next_state = %{
      state
      | simulation: Simulation.remove_entity(state.simulation, network_id),
        channels: Map.delete(state.channels, network_id),
        monitors: monitors
    }

    case departing_entity do
      %{kind: :player, group_id: party_id} when is_binary(party_id) ->
        reassign_or_remove_party_hirelings(next_state, party_id)

      _entity ->
        next_state
    end
  end

  defp next_network_id(simulation) do
    simulation.entities
    |> Map.keys()
    |> Enum.filter(&(&1 < @hireling_id_base))
    |> Enum.max(fn -> 9_999 end)
    |> Kernel.+(1)
  end

  defp maybe_restore_corpse(simulation, %Entity{spirit: true} = player, attrs) do
    corpse = Map.get(attrs, :recovery_corpse)
    x = checkpoint_value(corpse, "x")
    z = checkpoint_value(corpse, "z")
    remaining_ticks = checkpoint_value(corpse, "remaining_ticks")

    if is_integer(x) and is_integer(z) do
      corpse_id = next_network_id(simulation)

      restored = %Entity{
        id: corpse_id,
        kind: :corpse,
        name: "#{player.name}'s corpse",
        position: %{x: x, z: z},
        spawn_position: %{x: x, z: z},
        hp: 1,
        max_hp: 1,
        corpse_owner_id: player.id,
        corpse_move_tick:
          if(is_integer(remaining_ticks) and remaining_ticks > 0,
            do: simulation.tick + remaining_ticks,
            else: nil
          ),
        speed_per_tick: 0
      }

      simulation
      |> Simulation.add_entity(restored)
      |> Map.update!(:next_network_id, &max(&1, corpse_id + 1))
    else
      simulation
    end
  end

  defp maybe_restore_corpse(simulation, _player, _attrs), do: simulation

  defp checkpoint_value(checkpoint, key) when is_map(checkpoint) do
    atom_key = String.to_existing_atom(key)
    Map.get(checkpoint, key) || Map.get(checkpoint, atom_key)
  rescue
    ArgumentError -> Map.get(checkpoint, key)
  end

  defp checkpoint_value(_checkpoint, _key), do: nil

  defp find_player_entity(simulation, durable_id) do
    Enum.find_value(simulation.entities, fn
      {_network_id, %{kind: :player, durable_id: ^durable_id} = entity} -> entity
      _entity -> nil
    end)
  end

  defp reconcile_party_hirelings(state, nil), do: state

  defp reconcile_party_hirelings(state, party_id) do
    case Groups.get_runtime_party(party_id) do
      nil ->
        remove_party_hirelings(state, party_id)

      party ->
        member_ids = MapSet.new(party.members, & &1.character_id)
        simulation = synchronize_player_party(state.simulation, party_id, member_ids)
        state = %{state | simulation: simulation}

        case party_commander(state.simulation, party) do
          nil ->
            remove_party_hirelings(state, party_id)

          commander ->
            live_contracts =
              Enum.filter(
                party.hireling_contracts,
                &(&1.status in ["active", "grace"])
              )
              |> Enum.sort_by(& &1.id)

            state
            |> remove_stale_party_hirelings(party_id, live_contracts)
            |> materialize_contracts(party_id, commander, live_contracts)
        end
    end
  end

  defp synchronize_player_party(simulation, party_id, member_ids) do
    entities =
      Map.new(simulation.entities, fn {network_id, entity} ->
        entity =
          cond do
            entity.kind != :player ->
              entity

            MapSet.member?(member_ids, entity.durable_id) ->
              %{entity | group_id: party_id}

            entity.group_id == party_id ->
              %{entity | group_id: nil}

            true ->
              entity
          end

        {network_id, entity}
      end)

    %{simulation | entities: entities}
  end

  defp party_commander(simulation, party) do
    players =
      simulation.entities
      |> Map.values()
      |> Enum.filter(&(&1.kind == :player and &1.group_id == party.id))

    Enum.find(players, &(&1.durable_id == party.leader_character_id)) ||
      Enum.min_by(players, & &1.id, fn -> nil end)
  end

  defp remove_stale_party_hirelings(state, party_id, live_contracts) do
    live_ids = MapSet.new(live_contracts, & &1.id)

    stale_contract_ids =
      state.hireling_entities
      |> Enum.filter(fn {contract_id, metadata} ->
        metadata.party_id == party_id and not MapSet.member?(live_ids, contract_id)
      end)
      |> Enum.map(&elem(&1, 0))

    Enum.reduce(stale_contract_ids, state, &remove_contract_entity(&2, &1))
  end

  defp materialize_contracts(state, party_id, commander, contracts) do
    Enum.reduce(contracts, state, fn contract, acc ->
      acc
      |> materialize_contract(party_id, commander, contract)
      |> track_grace_contract(contract)
    end)
  end

  defp materialize_contract(state, party_id, commander, contract) do
    case contract_entity_id(state, contract.id) do
      {:ok, entity_id} ->
        update_materialized_hireling(state, entity_id, party_id, commander, contract)

      :error ->
        entity_id = deterministic_hireling_id(contract.id, state.simulation.entities)
        offering = contract_offering(contract)

        entity =
          StarterZone.hireling(entity_id, %{
            durable_id: contract.id,
            name: offering.name,
            class_id: offering.class_key,
            group_id: party_id,
            level: commander.level,
            position: hireling_spawn_position(commander.position, contract.id),
            commander_id: commander.id,
            ai_order: "follow"
          })
          |> Map.put(:npc_id, contract.npc_key)

        %{
          state
          | simulation: Simulation.add_entity(state.simulation, entity),
            hireling_entities:
              Map.put(state.hireling_entities, contract.id, %{
                entity_id: entity_id,
                party_id: party_id
              })
        }
    end
  end

  defp update_materialized_hireling(state, entity_id, party_id, commander, contract) do
    offering = contract_offering(contract)

    entities =
      Map.update(state.simulation.entities, entity_id, nil, fn
        nil ->
          nil

        entity ->
          %{
            entity
            | durable_id: contract.id,
              npc_id: contract.npc_key,
              name: offering.name,
              class_id: offering.class_key,
              group_id: party_id,
              commander_id: commander.id,
              level: commander.level
          }
      end)

    %{
      state
      | simulation: %{state.simulation | entities: entities},
        hireling_entities:
          Map.put(state.hireling_entities, contract.id, %{
            entity_id: entity_id,
            party_id: party_id
          })
    }
  end

  defp contract_entity_id(state, contract_id) do
    with %{entity_id: entity_id} <- Map.get(state.hireling_entities, contract_id),
         %{kind: :hireling, durable_id: ^contract_id} <-
           Map.get(state.simulation.entities, entity_id) do
      {:ok, entity_id}
    else
      _not_mapped ->
        case Enum.find(state.simulation.entities, fn
               {_entity_id, %{kind: :hireling, durable_id: ^contract_id}} -> true
               _entity -> false
             end) do
          {entity_id, _entity} -> {:ok, entity_id}
          nil -> :error
        end
    end
  end

  defp track_grace_contract(state, %{status: "grace"} = contract) do
    %{state | grace_contracts: Map.put(state.grace_contracts, contract.id, contract.party_id)}
  end

  defp track_grace_contract(state, contract) do
    %{state | grace_contracts: Map.delete(state.grace_contracts, contract.id)}
  end

  defp resolve_ready_grace_contracts(state) do
    Enum.reduce(state.grace_contracts, state, fn {contract_id, _party_id}, acc ->
      case contract_entity(acc, contract_id) do
        nil ->
          %{acc | grace_contracts: Map.delete(acc.grace_contracts, contract_id)}

        entity ->
          if hireling_in_combat?(entity) do
            acc
          else
            case Groups.resolve_grace(contract_id, false) do
              {:ok, _dismissed} -> remove_contract_entity(acc, contract_id)
              {:error, :not_in_grace} -> remove_contract_entity(acc, contract_id)
              {:error, :contract_not_found} -> remove_contract_entity(acc, contract_id)
              {:error, _reason} -> acc
            end
          end
      end
    end)
  end

  defp hireling_in_combat?(entity) do
    not is_nil(entity.target_id) or not is_nil(entity.attack_target_id) or
      map_size(entity.threat) > 0
  end

  defp contract_entity(state, contract_id) do
    with {:ok, entity_id} <- contract_entity_id(state, contract_id) do
      Map.get(state.simulation.entities, entity_id)
    else
      :error -> nil
    end
  end

  defp reassign_or_remove_party_hirelings(state, party_id) do
    remaining_players =
      state.simulation.entities
      |> Map.values()
      |> Enum.filter(&(&1.kind == :player and &1.group_id == party_id))

    case Enum.min_by(remaining_players, & &1.id, fn -> nil end) do
      nil ->
        remove_party_hirelings(state, party_id)

      commander ->
        entity_ids =
          state.hireling_entities
          |> Enum.filter(fn {_contract_id, metadata} -> metadata.party_id == party_id end)
          |> Enum.map(fn {_contract_id, metadata} -> metadata.entity_id end)

        entities =
          Enum.reduce(entity_ids, state.simulation.entities, fn entity_id, entities ->
            update_in(entities[entity_id], fn
              nil -> nil
              entity -> %{entity | commander_id: commander.id}
            end)
          end)

        %{state | simulation: %{state.simulation | entities: entities}}
    end
  end

  defp remove_party_hirelings(state, party_id) do
    state.hireling_entities
    |> Enum.filter(fn {_contract_id, metadata} -> metadata.party_id == party_id end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.reduce(state, &remove_contract_entity(&2, &1))
  end

  defp remove_contract_entity(state, contract_id) do
    case Map.pop(state.hireling_entities, contract_id) do
      {nil, hireling_entities} ->
        %{
          state
          | hireling_entities: hireling_entities,
            grace_contracts: Map.delete(state.grace_contracts, contract_id)
        }

      {%{entity_id: entity_id}, hireling_entities} ->
        %{
          state
          | simulation: Simulation.remove_entity(state.simulation, entity_id),
            hireling_entities: hireling_entities,
            grace_contracts: Map.delete(state.grace_contracts, contract_id)
        }
    end
  end

  defp party_hireling_entity_ids(state, party_id) do
    state.hireling_entities
    |> Enum.filter(fn {_contract_id, metadata} -> metadata.party_id == party_id end)
    |> Map.new(fn {contract_id, metadata} -> {contract_id, metadata.entity_id} end)
  end

  defp deterministic_hireling_id(contract_id, entities) do
    candidate = @hireling_id_base + :erlang.phash2(contract_id, @hireling_id_range)
    available_hireling_id(candidate, entities, 0)
  end

  defp available_hireling_id(candidate, entities, attempts) when attempts < @hireling_id_range do
    if Map.has_key?(entities, candidate) do
      offset = rem(candidate - @hireling_id_base + 1, @hireling_id_range)
      available_hireling_id(@hireling_id_base + offset, entities, attempts + 1)
    else
      candidate
    end
  end

  defp contract_offering(contract) do
    case RecruiterCatalog.fetch(contract.npc_key) do
      {:ok, offering} ->
        offering

      {:error, :hireling_not_found} ->
        %{
          name: contract.npc_key |> String.replace("_", " ") |> String.capitalize(),
          class_key: fallback_class(contract.role_key)
        }
    end
  end

  defp fallback_class("healer"), do: "cleric"
  defp fallback_class("crowd_control"), do: "enchanter"
  defp fallback_class("ranged_dps"), do: "ranger"
  defp fallback_class("support"), do: "druid"
  defp fallback_class("melee_dps"), do: "rogue"
  defp fallback_class(_role), do: "vanguard"

  defp hireling_spawn_position(position, contract_id) do
    hash = :erlang.phash2(contract_id, 20_001)

    %{
      x: position.x + rem(hash, 201) - 100,
      z: position.z + rem(div(hash, 201), 201) - 100
    }
  end
end
