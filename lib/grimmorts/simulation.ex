defmodule Grimmorts.Simulation do
  @moduledoc """
  Pure authoritative movement and combat simulation.

  The zone process owns orchestration and network I/O. This module accepts an
  immutable state, applies an ordered command batch, and returns a new state.
  """

  alias Grimmorts.Content
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.Entity
  alias Grimmorts.Simulation.Geometry
  alias Grimmorts.Simulation.RNG
  alias Grimmorts.Simulation.State
  alias Grimmorts.World.Navigation

  @ticks_per_second 20
  @basic_attack_period 40
  @npc_respawn_ticks 600
  @melee_range 220
  @corpse_recovery_range 300
  @corpse_shrine_ticks 36_000
  @port_channel_ticks 200
  @port_gather_range 800
  @hireling_follow_range 400
  @hireling_heal_range 1_400
  @hireling_ai_period 4
  @out_of_combat_regen_delay_ticks 10 * @ticks_per_second
  @rest_regen_period_ticks 2 * @ticks_per_second
  @travel_resource_regen_period_ticks 5 * @ticks_per_second

  @spec queue(State.t(), Command.t()) :: State.t()
  def queue(%State{} = state, %Command{} = command) do
    %{state | commands: [command | state.commands]}
  end

  @spec step(State.t()) :: State.t()
  def step(%State{} = state) do
    next_tick = state.tick + 1

    state
    |> Map.put(:tick, next_tick)
    |> Map.put(:events, [])
    |> apply_commands()
    |> expire_statuses()
    |> cancel_invalid_ports()
    |> complete_ports()
    |> think()
    |> update_attack_chases()
    |> move_entities()
    |> discover_areas()
    |> resolve_basic_attacks()
    |> regenerate_entities()
    |> respawn_entities()
    |> move_expired_corpses()
    |> Map.put(:commands, [])
  end

  @spec add_entity(State.t(), Entity.t()) :: State.t()
  def add_entity(%State{} = state, %Entity{} = entity) do
    %{state | entities: Map.put(state.entities, entity.id, entity)}
  end

  @spec remove_entity(State.t(), non_neg_integer()) :: State.t()
  def remove_entity(%State{} = state, entity_id) do
    %{state | entities: Map.delete(state.entities, entity_id)}
  end

  @doc """
  Applies earned XP to debt first, then credits the remainder to progression.
  """
  @spec grant_xp(State.t(), non_neg_integer(), non_neg_integer()) :: State.t()
  def grant_xp(%State{} = state, entity_id, amount)
      when is_integer(amount) and amount >= 0 do
    case Map.get(state.entities, entity_id) do
      %Entity{kind: :player} = player ->
        debt_paid = min(player.xp_debt, amount)
        gained = amount - debt_paid

        updated = %{
          player
          | xp_debt: player.xp_debt - debt_paid,
            xp: player.xp + gained
        }

        state
        |> put_entity(updated)
        |> event(%{
          type: "xp_granted",
          entity_id: player.id,
          amount: amount,
          debt_paid: debt_paid,
          xp_gained: gained
        })

      _ ->
        state
    end
  end

  @spec snapshot(State.t()) :: map()
  def snapshot(%State{} = state) do
    %{
      protocol_version: 1,
      content_version: state.content_version,
      zone_id: state.zone_id,
      instance_id: state.instance_id,
      server_tick: state.tick,
      tick_rate: @ticks_per_second,
      entities:
        state.entities
        |> Map.values()
        |> Enum.sort_by(& &1.id)
        |> Enum.map(&Entity.public_view/1),
      events: Enum.reverse(state.events)
    }
  end

  defp apply_commands(state) do
    state.commands
    |> Enum.sort_by(&{&1.actor_id, &1.client_seq})
    |> Enum.reduce(state, fn command, acc ->
      last_sequence = Map.get(acc.last_client_sequences, command.actor_id, -1)

      if command.client_seq > last_sequence do
        acc
        |> apply_command(command)
        |> put_in([Access.key(:last_client_sequences), command.actor_id], command.client_seq)
      else
        reject(acc, command, :duplicate)
      end
    end)
  end

  defp apply_command(state, %Command{type: :move_to} = command) do
    case living_entity(state, command.actor_id) do
      {:ok, actor} ->
        cond do
          movement_blocked?(actor, state.tick) ->
            reject(state, command, :movement_blocked)

          true ->
            with {:ok, destination} <- destination(command.payload, state.bounds),
                 {:ok, path} <-
                   Navigation.path(
                     actor.position,
                     destination,
                     state.obstacles,
                     state.bounds
                   ) do
              state
              |> put_entity(assign_path(%{actor | attack_target_id: nil}, path))
              |> accept(command, %{destination: destination})
            else
              {:error, :unwalkable_destination} ->
                reject(state, command, :unwalkable_destination)

              {:error, :path_blocked} ->
                reject(state, command, :path_blocked)

              _error ->
                reject(state, command, :invalid_destination)
            end
        end

      :error ->
        reject(state, command, :invalid_actor)
    end
  end

  defp apply_command(state, %Command{type: :stop} = command) do
    with {:ok, actor} <- living_entity(state, command.actor_id) do
      state
      |> put_entity(%{actor | destination: nil, path: [], attack_target_id: nil})
      |> accept(command)
    else
      _ -> reject(state, command, :invalid_actor)
    end
  end

  defp apply_command(state, %Command{type: :select_target} = command) do
    select_target(state, command)
  end

  defp apply_command(state, %Command{type: :basic_attack} = command) do
    set_target(state, command)
  end

  defp apply_command(state, %Command{type: :cast_ability} = command) do
    cast_ability(state, command)
  end

  defp apply_command(state, %Command{type: :interact} = command) do
    interact(state, command)
  end

  defp apply_command(state, %Command{type: :loot_decision} = command) do
    request_loot_decision(state, command)
  end

  defp apply_command(state, %Command{type: :hireling_order} = command) do
    order_hireling(state, command)
  end

  defp apply_command(state, %Command{} = command) do
    accept(state, command)
  end

  defp order_hireling(state, command) do
    hireling_id = payload_integer(command.payload, "hireling_id")

    order =
      command.payload
      |> payload_string("order")
      |> then(&(&1 || payload_string(command.payload, "option")))
      |> normalize_hireling_order()

    ordered_target_id = payload_integer(command.payload, "target_id")

    with {:ok, actor} <- living_entity(state, command.actor_id),
         true <- actor.kind == :player and not actor.spirit,
         %Entity{kind: :hireling} = hireling <- Map.get(state.entities, hireling_id),
         true <- not is_nil(actor.group_id) and actor.group_id == hireling.group_id,
         true <- order in ~w(follow hold assist crowd_control pull retreat) do
      rally_position =
        case order do
          "hold" -> hireling.position
          "retreat" -> actor.position
          _ -> hireling.rally_position
        end

      hireling = %{
        hireling
        | commander_id: actor.id,
          ai_order: order,
          ordered_target_id: ordered_target_id,
          rally_position: rally_position,
          target_id:
            if(order in ["hold", "retreat", "follow"], do: nil, else: hireling.target_id),
          attack_target_id:
            if(order in ["hold", "retreat", "follow"],
              do: nil,
              else: hireling.attack_target_id
            ),
          destination: if(order == "hold", do: nil, else: hireling.destination),
          path: if(order == "hold", do: [], else: hireling.path)
      }

      state
      |> put_entity(hireling)
      |> accept(command)
      |> event(%{
        type: "hireling_order",
        actor_id: actor.id,
        hireling_id: hireling.id,
        order: order
      })
    else
      _ -> reject(state, command, :invalid_hireling_order)
    end
  end

  defp interact(state, command) do
    actor = Map.get(state.entities, command.actor_id)
    target = Map.get(state.entities, payload_integer(command.payload, "target_id"))

    cond do
      match?(%Entity{kind: :player, spirit: true}, actor) and
          match?(
            %Entity{kind: :corpse, corpse_owner_id: owner_id} when owner_id == actor.id,
            target
          ) ->
        recover_corpse(state, command)

      match?(%Entity{kind: :player, spirit: false, dead: false}, actor) and
        match?(%Entity{}, target) and in_range?(actor, target, @corpse_recovery_range) ->
        state
        |> accept(command, %{target_id: target.id})
        |> event(%{
          type: "interaction_requested",
          actor_id: actor.id,
          target_id: target.id,
          target_kind: Atom.to_string(target.kind)
        })
        |> maybe_anchor_unlock(actor.id, target.id)
        |> maybe_interaction_objective(actor.id, target.id)

      true ->
        reject(state, command, :invalid_interaction)
    end
  end

  defp request_loot_decision(state, command) do
    loot_id = payload_string(command.payload, "loot_id")
    option = payload_string(command.payload, "option")

    with %Entity{kind: :player, dead: false, spirit: false} = actor <-
           Map.get(state.entities, command.actor_id),
         true <- is_binary(loot_id) and loot_id != "",
         true <- option in ["take", "leave"] do
      state
      |> accept(command)
      |> event(%{
        type: "loot_decision_requested",
        actor_id: actor.id,
        character_id: actor.durable_id,
        loot_id: loot_id,
        decision: option
      })
    else
      _ -> reject(state, command, :invalid_loot_decision)
    end
  end

  defp maybe_interaction_objective(state, actor_id, entity_id) do
    case Map.get(state.entities, entity_id) do
      %Entity{kind: :npc, interaction_id: interaction_id} when is_binary(interaction_id) ->
        emit_quest_objective_once(
          state,
          actor_id,
          entity_id,
          "speak",
          interaction_id
        )

      _ ->
        state
    end
  end

  defp maybe_anchor_unlock(state, actor_id, entity_id) do
    player = Map.get(state.entities, actor_id)
    anchor = Map.get(state.entities, entity_id)

    case {player, anchor} do
      {
        %Entity{kind: :player, durable_id: character_id} = player,
        %Entity{kind: :anchor, anchor_id: anchor_id}
      }
      when is_binary(anchor_id) ->
        if anchor_id in player.unlocked_anchors do
          state
        else
          updated = %{
            player
            | unlocked_anchors: Enum.sort([anchor_id | player.unlocked_anchors])
          }

          character_key = character_id || "entity-#{player.id}"

          state
          |> put_entity(updated)
          |> event(%{
            type: "anchor_unlocked",
            event_key: "anchor-unlock:#{character_key}:#{anchor_id}",
            instance_id: state.instance_id,
            character_id: character_id,
            actor_id: player.id,
            entity_id: anchor.id,
            anchor_id: anchor_id,
            server_tick: state.tick
          })
        end

      _other ->
        state
    end
  end

  defp recover_corpse(state, command) do
    corpse_id = payload_integer(command.payload, "target_id")

    with %Entity{kind: :player, spirit: true} = player <-
           Map.get(state.entities, command.actor_id),
         %Entity{kind: :corpse, corpse_owner_id: owner_id} = corpse <-
           Map.get(state.entities, corpse_id),
         true <- owner_id == player.id,
         true <- in_range?(player, corpse, @corpse_recovery_range) do
      restored = %{
        player
        | spirit: false,
          hp: player.max_hp,
          resource: player.max_resource,
          position: corpse.position,
          xp_debt: remaining_debt(player.xp_debt, 50),
          destination: nil,
          path: [],
          statuses: %{},
          resting: false
      }

      state
      |> put_entity(restored)
      |> remove_entity(corpse.id)
      |> accept(command)
      |> event(%{
        type: "corpse_recovered",
        actor_id: player.id,
        corpse_id: corpse.id,
        debt_remaining: restored.xp_debt
      })
    else
      _ -> reject(state, command, :invalid_corpse_recovery)
    end
  end

  defp set_target(state, command) do
    target_id = payload_integer(command.payload, "target_id")

    with {:ok, actor} <- living_entity(state, command.actor_id),
         {:ok, target} <- living_entity(state, target_id),
         true <- actor.id != target.id,
         true <- combatant?(actor) and combatant?(target),
         true <- hostile?(actor, target) do
      state
      |> put_entity(%{actor | target_id: target.id, attack_target_id: target.id})
      |> mark_combat_activity([actor.id, target.id])
      |> accept(command, %{target_id: target.id})
      |> event(%{
        type: "attack_started",
        actor_id: actor.id,
        target_id: target.id,
        attack_range: attack_range(actor)
      })
    else
      _ -> reject(state, command, :invalid_target)
    end
  end

  defp select_target(state, command) do
    target_id = payload_integer(command.payload, "target_id")

    with {:ok, actor} <- living_entity(state, command.actor_id),
         {:ok, target} <- living_entity(state, target_id),
         true <- selectable?(actor, target) do
      state
      |> put_entity(%{actor | target_id: target.id})
      |> accept(command, %{target_id: target.id})
      |> event(%{type: "target_selected", actor_id: actor.id, target_id: target.id})
    else
      _ -> reject(state, command, :invalid_target)
    end
  end

  defp cast_ability(state, command) do
    ability_id = payload_string(command.payload, "ability_id")

    with {:ok, actor} <- living_entity(state, command.actor_id),
         false <- actor.spirit,
         true <- is_binary(actor.class_id),
         {:ok, ability} <- Content.ability(actor.class_id, ability_id) do
      cond do
        not cooldown_ready?(actor, ability_id, state.tick) ->
          reject(state, command, :cooldown)

        actor.resource < resource_cost(ability) ->
          reject(state, command, :insufficient_resource)

        true ->
          perform_ability(state, actor, ability, command)
      end
    else
      _ -> reject(state, command, :ability_unavailable)
    end
  end

  defp perform_ability(state, actor, %{"effect" => "group_port"} = ability, command) do
    anchor =
      payload_string(command.payload, "anchor") ||
        farthest_unlocked_anchor(state, actor)

    cond do
      entity_in_combat?(state, actor) ->
        reject(state, command, :in_combat)

      not is_binary(anchor) or not Map.has_key?(state.anchors, anchor) ->
        reject(state, command, :unknown_anchor)

      anchor not in actor.unlocked_anchors ->
        reject(state, command, :anchor_locked)

      is_map(actor.port_channel) ->
        reject(state, command, :already_channeling)

      true ->
        actor =
          actor
          |> commit_ability(ability, state.tick)
          |> Map.put(:destination, nil)
          |> Map.put(:path, [])
          |> Map.put(:attack_target_id, nil)
          |> Map.put(:port_channel, %{
            anchor: anchor,
            completes_at: state.tick + @port_channel_ticks
          })

        state
        |> put_entity(actor)
        |> accept(command)
        |> event(%{
          type: "port_started",
          actor_id: actor.id,
          anchor: anchor,
          completes_at: state.tick + @port_channel_ticks,
          ability_id: ability["id"],
          resource_after: actor.resource,
          cooldown_ready_tick: actor.cooldowns[ability["id"]]
        })
    end
  end

  defp perform_ability(state, actor, ability, command) do
    case ability["targeting"] do
      "ground" ->
        perform_ground_ability(state, actor, ability, command)

      "self" ->
        perform_targeted_ability(state, actor, actor, ability, command)

      _target ->
        target_id = payload_integer(command.payload, "target_id") || actor.target_id || actor.id

        case living_entity(state, target_id) do
          {:ok, target} -> perform_targeted_ability(state, actor, target, ability, command)
          :error -> reject(state, command, :invalid_target)
        end
    end
  end

  defp farthest_unlocked_anchor(state, actor) do
    actor.unlocked_anchors
    |> Enum.uniq()
    |> Enum.flat_map(fn anchor_id ->
      case Map.fetch(state.anchors, anchor_id) do
        {:ok, position} -> [{anchor_id, position}]
        :error -> []
      end
    end)
    |> Enum.max_by(
      fn {anchor_id, position} ->
        {distance_squared(actor.position, position), anchor_id}
      end,
      fn -> nil end
    )
    |> case do
      {anchor_id, _position} -> anchor_id
      nil -> nil
    end
  end

  defp perform_targeted_ability(state, actor, target, ability, command) do
    with true <- valid_ability_target?(ability, actor, target),
         true <- in_range?(actor, target, round(ability["range"] * 100)),
         true <- line_of_sight?(state, actor, target) do
      actor = commit_ability(actor, ability, state.tick)

      state
      |> put_entity(actor)
      |> maybe_mark_ability_combat(actor, target, ability)
      |> accept(command, %{target_id: target.id})
      |> event(%{
        type: "ability_cast",
        actor_id: actor.id,
        target_id: target.id,
        ability_id: ability["id"],
        effect: ability["effect"],
        targeting: ability["targeting"],
        resource_cost: resource_cost(ability),
        resource_after: actor.resource,
        cooldown_ready_tick: actor.cooldowns[ability["id"]],
        x: target.position.x,
        z: target.position.z
      })
      |> apply_effect(actor, target, ability)
    else
      false -> reject(state, command, :invalid_target_or_range)
    end
  end

  defp perform_ground_ability(state, actor, ability, command) do
    range = round(ability["range"] * 100)

    with {:ok, point} <- ground_point(command.payload, state.bounds),
         true <- in_position_range?(actor.position, point, range),
         true <- Geometry.line_of_sight?(actor.position, point, state.obstacles) do
      actor = commit_ability(actor, ability, state.tick)
      radius = round(Map.get(ability, "radius", 1) * 100)

      state
      |> put_entity(actor)
      |> accept(command, %{x: point.x, z: point.z})
      |> event(%{
        type: "ability_cast",
        actor_id: actor.id,
        target_id: nil,
        ability_id: ability["id"],
        effect: ability["effect"],
        targeting: "ground",
        resource_cost: resource_cost(ability),
        resource_after: actor.resource,
        cooldown_ready_tick: actor.cooldowns[ability["id"]],
        x: point.x,
        z: point.z,
        radius: radius
      })
      |> apply_ground_effect(actor, point, radius, ability)
    else
      _ -> reject(state, command, :invalid_ground_target)
    end
  end

  defp apply_effect(state, actor, target, %{"effect" => effect, "power" => power} = ability)
       when effect in ["damage", "interrupt"] do
    damage(state, actor, target, power, ability["id"])
  end

  defp apply_effect(state, actor, target, %{"effect" => effect, "power" => power} = ability)
       when effect in ["damage_stun", "damage_root"] do
    status = if effect == "damage_stun", do: "stunned", else: "rooted"
    duration = if effect == "damage_stun", do: 30, else: 100

    state
    |> damage(actor, target, power, ability["id"])
    |> add_status(target.id, status, state.tick + duration)
  end

  defp apply_effect(state, actor, target, %{"effect" => "heal", "power" => power} = ability) do
    heal(state, target.id, power, actor.id, ability["id"])
  end

  defp apply_effect(
         state,
         actor,
         target,
         %{"effect" => "heal_over_time", "power" => power} = ability
       ) do
    state
    |> heal(target.id, power, actor.id, ability["id"])
    |> add_status(target.id, "renewing", state.tick + 100)
  end

  defp apply_effect(state, _actor, target, %{"effect" => "mez", "power" => power}) do
    state
    |> update_entity(target.id, fn entity ->
      %{entity | target_id: nil, attack_target_id: nil, destination: nil, path: []}
    end)
    |> add_status(target.id, "mezzed", state.tick + power)
  end

  defp apply_effect(state, _actor, target, %{"effect" => "lull", "power" => power}) do
    add_status(state, target.id, "lulled", state.tick + power * 4)
  end

  defp apply_effect(state, actor, target, %{"effect" => "taunt"}) do
    update_entity(state, target.id, fn entity ->
      highest = entity.threat |> Map.values() |> Enum.max(fn -> 0 end)

      %{
        entity
        | threat: Map.put(entity.threat, actor.id, highest + 100),
          target_id: actor.id,
          attack_target_id: actor.id
      }
    end)
  end

  defp apply_effect(
         state,
         actor,
         %Entity{kind: :corpse, corpse_owner_id: owner_id} = corpse,
         %{"effect" => "resurrect"}
       ) do
    case Map.get(state.entities, owner_id) do
      %Entity{kind: :player, spirit: true} = owner ->
        restored = %{
          owner
          | spirit: false,
            hp: max(div(owner.max_hp, 2), 1),
            resource: max(div(owner.max_resource, 2), 1),
            position: corpse.position,
            xp_debt: remaining_debt(owner.xp_debt, 80),
            destination: nil,
            path: [],
            statuses: %{},
            last_combat_tick: state.tick,
            resting: false
        }

        state
        |> put_entity(restored)
        |> remove_entity(corpse.id)
        |> event(%{
          type: "resurrected",
          actor_id: actor.id,
          target_id: owner.id,
          corpse_id: corpse.id,
          debt_remaining: restored.xp_debt
        })

      _ ->
        state
    end
  end

  defp apply_effect(state, _actor, target, %{"effect" => "resurrect"}) do
    update_entity(state, target.id, fn entity ->
      if entity.dead do
        %{
          entity
          | dead: false,
            hp: max(div(entity.max_hp, 2), 1),
            respawn_tick: nil,
            last_combat_tick: state.tick,
            resting: false
        }
      else
        entity
      end
    end)
  end

  defp apply_effect(
         state,
         actor,
         target,
         %{"effect" => "restore_resource", "power" => power} = ability
       ) do
    before = target.resource
    after_restore = min(target.resource + power, target.max_resource)

    state
    |> update_entity(target.id, &%{&1 | resource: after_restore})
    |> event(%{
      type: "resource_restored",
      source_id: actor.id,
      target_id: target.id,
      ability_id: ability["id"],
      amount: after_restore - before,
      resource_after: after_restore
    })
  end

  defp apply_effect(state, _actor, target, %{"effect" => "cleanse"}) do
    harmful = ~w(lulled mezzed rooted stunned)
    removed = target.statuses |> Map.keys() |> Enum.filter(&(&1 in harmful)) |> Enum.sort()

    state
    |> update_entity(target.id, fn entity ->
      %{entity | statuses: Map.drop(entity.statuses, harmful)}
    end)
    |> event(%{type: "statuses_cleansed", entity_id: target.id, statuses: removed})
  end

  defp apply_effect(state, _actor, target, %{"effect" => effect, "power" => power})
       when effect in ["guard", "fortify", "evade", "reveal"] do
    add_status(state, target.id, effect, state.tick + max(power * 2, 60))
  end

  defp apply_effect(state, _actor, _target, _ability), do: state

  defp apply_ground_effect(
         state,
         actor,
         point,
         radius,
         %{"effect" => "area_damage", "power" => power} = ability
       ) do
    targets =
      state.entities
      |> Map.values()
      |> Enum.filter(fn target ->
        combatant?(target) and hostile?(actor, target) and
          in_position_range?(target.position, point, radius) and
          Geometry.line_of_sight?(point, target.position, state.obstacles)
      end)
      |> Enum.sort_by(& &1.id)

    state =
      Enum.reduce(targets, state, fn target, acc ->
        damage(acc, actor, target, power, ability["id"])
      end)

    event(state, %{
      type: "ground_effect_resolved",
      actor_id: actor.id,
      ability_id: ability["id"],
      effect: ability["effect"],
      x: point.x,
      z: point.z,
      radius: radius,
      affected_ids: Enum.map(targets, & &1.id)
    })
  end

  defp apply_ground_effect(
         state,
         actor,
         point,
         radius,
         %{"effect" => "guard", "power" => power} = ability
       ) do
    targets =
      state.entities
      |> Map.values()
      |> Enum.filter(fn target ->
        target.kind in [:player, :hireling] and
          not target.dead and
          not target.spirit and
          same_party?(actor, target) and
          in_position_range?(target.position, point, radius)
      end)
      |> Enum.sort_by(& &1.id)

    state =
      Enum.reduce(targets, state, fn target, acc ->
        add_status(acc, target.id, "guard", state.tick + max(power * 2, 60))
      end)

    event(state, %{
      type: "ground_effect_resolved",
      actor_id: actor.id,
      ability_id: ability["id"],
      effect: ability["effect"],
      x: point.x,
      z: point.z,
      radius: radius,
      affected_ids: Enum.map(targets, & &1.id)
    })
  end

  defp apply_ground_effect(state, actor, point, radius, ability) do
    event(state, %{
      type: "ground_effect_resolved",
      actor_id: actor.id,
      ability_id: ability["id"],
      effect: ability["effect"],
      x: point.x,
      z: point.z,
      radius: radius,
      affected_ids: []
    })
  end

  defp expire_statuses(state) do
    entities =
      Map.new(state.entities, fn {id, entity} ->
        statuses =
          Map.reject(entity.statuses, fn {_status, expires_at} -> expires_at <= state.tick end)

        {id, %{entity | statuses: statuses}}
      end)

    %{state | entities: entities}
  end

  defp complete_ports(state) do
    state.entities
    |> Map.values()
    |> Enum.sort_by(& &1.id)
    |> Enum.filter(fn entity ->
      is_map(entity.port_channel) and entity.port_channel.completes_at <= state.tick
    end)
    |> Enum.reduce(state, &complete_port/2)
  end

  defp complete_port(caster, state) do
    case Map.fetch(state.anchors, caster.port_channel.anchor) do
      {:ok, anchor_position} ->
        {entities, member_ids} =
          Enum.reduce(state.entities, {%{}, []}, fn {id, entity}, {entities, member_ids} ->
            eligible? =
              entity.kind in [:player, :hireling] and
                not entity.dead and
                not entity.spirit and
                same_party?(caster, entity) and
                in_range?(caster, entity, @port_gather_range)

            updated =
              cond do
                eligible? ->
                  %{
                    entity
                    | position: anchor_position,
                      destination: nil,
                      path: [],
                      target_id: nil,
                      attack_target_id: nil,
                      port_channel: if(entity.id == caster.id, do: nil, else: entity.port_channel)
                  }

                entity.id == caster.id ->
                  %{entity | port_channel: nil}

                true ->
                  entity
              end

            ids = if eligible?, do: [entity.id | member_ids], else: member_ids
            {Map.put(entities, id, updated), ids}
          end)

        state
        |> Map.put(:entities, entities)
        |> event(%{
          type: "port_completed",
          actor_id: caster.id,
          anchor: caster.port_channel.anchor,
          member_ids: Enum.sort(member_ids)
        })

      :error ->
        interrupt_port(state, caster.id, "unknown_anchor")
    end
  end

  defp cancel_invalid_ports(state) do
    state.entities
    |> Map.values()
    |> Enum.sort_by(& &1.id)
    |> Enum.filter(&(is_map(&1.port_channel) and entity_in_combat?(state, &1)))
    |> Enum.reduce(state, fn entity, acc ->
      interrupt_port(acc, entity.id, "entered_combat")
    end)
  end

  defp think(state) when rem(state.tick, @hireling_ai_period) != 0, do: state

  defp think(state) do
    state.entities
    |> Map.values()
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce(state, fn entity, acc ->
      current = Map.get(acc.entities, entity.id, entity)

      cond do
        current.dead or current.spirit or status_active?(current, "mezzed", state.tick) ->
          acc

        current.kind == :npc and current.aggressive ->
          npc_think(acc, current)

        current.kind == :hireling ->
          hireling_think(acc, current)

        true ->
          acc
      end
    end)
  end

  defp npc_think(state, npc) do
    current_target = Map.get(state.entities, npc.target_id)

    cond do
      valid_hostile_target?(current_target) and within_leash?(npc, current_target) ->
        chase_target(state, npc, current_target)

      true ->
        target = highest_threat_target(state, npc) || nearest_aggro_target(state, npc)

        if target do
          state
          |> chase_target(npc, target)
          |> social_call(npc.id, target.id)
        else
          patrol_or_return_home(state, %{
            npc
            | target_id: nil,
              attack_target_id: nil,
              threat: %{}
          })
        end
    end
  end

  defp highest_threat_target(state, npc) do
    npc.threat
    |> Enum.map(fn {target_id, threat} -> {Map.get(state.entities, target_id), threat} end)
    |> Enum.filter(fn {target, _threat} -> valid_hostile_target?(target) end)
    |> Enum.filter(fn {target, _threat} -> within_leash?(npc, target) end)
    |> Enum.sort_by(fn {target, threat} -> {-threat, target.id} end)
    |> case do
      [{target, _threat} | _rest] -> target
      [] -> nil
    end
  end

  defp nearest_aggro_target(state, npc) do
    aggro_radius =
      if status_active?(npc, "lulled", state.tick),
        do: min(npc.aggro_radius, 250),
        else: npc.aggro_radius

    state.entities
    |> Map.values()
    |> Enum.filter(&valid_hostile_target?/1)
    |> Enum.filter(&in_range?(npc, &1, aggro_radius))
    |> Enum.filter(&within_leash?(npc, &1))
    |> Enum.filter(&line_of_sight?(state, npc, &1))
    |> Enum.min_by(&{distance_squared(npc.position, &1.position), &1.id}, fn -> nil end)
  end

  defp chase_target(state, npc, target) do
    updated =
      if in_range?(npc, target, attack_range(npc)) do
        %{
          npc
          | target_id: target.id,
            attack_target_id: target.id,
            destination: nil,
            path: []
        }
      else
        assign_path(
          %{npc | target_id: target.id, attack_target_id: target.id},
          navigation_path(state, npc.position, target.position)
        )
      end

    put_entity(state, updated)
  end

  defp social_call(state, caller_id, target_id) do
    caller = Map.fetch!(state.entities, caller_id)

    if is_nil(caller.assist_group) or status_active?(caller, "lulled", state.tick) do
      state
    else
      {state, assistants} =
        state.entities
        |> Map.values()
        |> Enum.sort_by(& &1.id)
        |> Enum.filter(fn candidate ->
          candidate.id != caller.id and
            candidate.kind == :npc and
            not candidate.dead and
            candidate.assist_group == caller.assist_group and
            is_nil(candidate.target_id) and
            not status_active?(candidate, "lulled", state.tick) and
            not status_active?(candidate, "mezzed", state.tick) and
            in_range?(caller, candidate, caller.assist_radius) and
            line_of_sight?(state, caller, candidate)
        end)
        |> Enum.reduce({state, []}, fn assistant, {acc, ids} ->
          target = Map.get(acc.entities, target_id)

          updated =
            assistant
            |> Map.put(:threat, Map.put(assistant.threat, target_id, 1))
            |> Map.put(:target_id, target_id)
            |> Map.put(:attack_target_id, target_id)
            |> assign_path(navigation_path(acc, assistant.position, target.position))

          {put_entity(acc, updated), [assistant.id | ids]}
        end)

      if assistants == [] do
        state
      else
        event(state, %{
          type: "social_call",
          caller_id: caller.id,
          target_id: target_id,
          assistant_ids: Enum.sort(assistants)
        })
      end
    end
  end

  defp patrol_or_return_home(state, npc) do
    cond do
      npc.spawn_position &&
          not in_position_range?(npc.position, npc.spawn_position, npc.leash_radius) ->
        put_entity(
          state,
          assign_path(npc, navigation_path(state, npc.position, npc.spawn_position))
        )

      not is_nil(npc.destination) ->
        put_entity(state, npc)

      npc.patrol_points != [] ->
        patrol_index = rem(npc.patrol_index, length(npc.patrol_points))
        point = Enum.at(npc.patrol_points, patrol_index)

        put_entity(
          state,
          assign_path(
            %{npc | patrol_index: patrol_index + 1},
            navigation_path(state, npc.position, point)
          )
        )

      true ->
        put_entity(state, %{npc | destination: nil, path: []})
    end
  end

  defp hireling_think(state, hireling) do
    case hireling.ai_order do
      "hold" -> put_entity(state, %{hireling | destination: nil, path: []})
      "retreat" -> retreat_hireling(state, hireling)
      "pull" -> pull_with_hireling(state, hireling)
      "crowd_control" -> crowd_control_with_hireling(state, hireling)
      "assist" -> role_ai(state, hireling)
      _ -> follow_or_role_ai(state, hireling)
    end
  end

  defp follow_or_role_ai(state, hireling) do
    if group_enemy(state, hireling) do
      role_ai(state, hireling)
    else
      follow_commander(state, hireling)
    end
  end

  defp follow_commander(state, hireling) do
    case Map.get(state.entities, hireling.commander_id) do
      %Entity{} = commander when not commander.dead ->
        if in_range?(hireling, commander, @hireling_follow_range) do
          put_entity(state, %{
            hireling
            | destination: nil,
              path: [],
              target_id: nil,
              attack_target_id: nil
          })
        else
          put_entity(
            state,
            assign_path(
              %{hireling | target_id: nil, attack_target_id: nil},
              navigation_path(state, hireling.position, commander.position)
            )
          )
        end

      _ ->
        put_entity(state, %{
          hireling
          | destination: nil,
            path: [],
            target_id: nil,
            attack_target_id: nil
        })
    end
  end

  defp role_ai(state, %Entity{role: "healer"} = hireling) do
    case most_injured_group_member(state, hireling) do
      nil -> assist_group_target(state, hireling)
      target -> hireling_heal(state, hireling, target)
    end
  end

  defp role_ai(state, %Entity{role: "tank"} = hireling) do
    case group_enemy(state, hireling) do
      nil ->
        follow_commander(state, hireling)

      target ->
        state
        |> update_entity(target.id, fn npc ->
          highest = npc.threat |> Map.values() |> Enum.max(fn -> 0 end)

          %{
            npc
            | threat: Map.put(npc.threat, hireling.id, highest + 100),
              target_id: hireling.id,
              attack_target_id: hireling.id
          }
        end)
        |> aim_hireling_at(hireling.id, target.id)
    end
  end

  defp role_ai(state, %Entity{role: "crowd_control"} = hireling) do
    state
    |> crowd_control_with_hireling(hireling)
    |> assist_group_target(Map.get(state.entities, hireling.id, hireling))
  end

  defp role_ai(state, hireling), do: assist_group_target(state, hireling)

  defp crowd_control_with_hireling(state, hireling) do
    ready? = Map.get(hireling.cooldowns, "hireling_mez", 0) <= state.tick
    primary_target_id = group_primary_target_id(state, hireling.group_id)

    target =
      state.entities
      |> Map.values()
      |> Enum.filter(fn entity ->
        entity.kind == :npc and
          not entity.dead and
          entity.id != primary_target_id and
          npc_engaged_with_group?(state, entity, hireling.group_id) and
          not status_active?(entity, "mezzed", state.tick) and
          in_range?(hireling, entity, 1_400) and
          line_of_sight?(state, hireling, entity)
      end)
      |> Enum.min_by(& &1.id, fn -> nil end)

    if ready? and target do
      state
      |> add_status(target.id, "mezzed", state.tick + 200)
      |> update_entity(
        target.id,
        &%{&1 | target_id: nil, attack_target_id: nil, destination: nil, path: []}
      )
      |> update_entity(hireling.id, fn current ->
        %{current | cooldowns: Map.put(current.cooldowns, "hireling_mez", state.tick + 160)}
      end)
      |> event(%{
        type: "hireling_action",
        hireling_id: hireling.id,
        action: "mez",
        target_id: target.id
      })
    else
      state
    end
  end

  defp pull_with_hireling(state, hireling) do
    target =
      case Map.get(state.entities, hireling.ordered_target_id) do
        %Entity{kind: :npc, dead: false} = npc -> npc
        _ -> nearest_npc(state, hireling)
      end

    if target do
      aim_hireling_at(state, hireling.id, target.id)
    else
      follow_commander(state, hireling)
    end
  end

  defp retreat_hireling(state, hireling) do
    rally =
      hireling.rally_position ||
        case Map.get(state.entities, hireling.commander_id) do
          %Entity{} = commander -> commander.position
          _ -> hireling.position
        end

    if in_position_range?(hireling.position, rally, 100) do
      put_entity(state, %{
        hireling
        | ai_order: "hold",
          destination: nil,
          path: [],
          target_id: nil,
          attack_target_id: nil
      })
    else
      put_entity(
        state,
        assign_path(
          %{hireling | target_id: nil, attack_target_id: nil},
          navigation_path(state, hireling.position, rally)
        )
      )
    end
  end

  defp assist_group_target(state, hireling) do
    case group_enemy(state, hireling) do
      nil -> follow_commander(state, hireling)
      target -> aim_hireling_at(state, hireling.id, target.id)
    end
  end

  defp aim_hireling_at(state, hireling_id, target_id) do
    hireling = Map.fetch!(state.entities, hireling_id)
    target = Map.fetch!(state.entities, target_id)

    updated =
      if in_range?(hireling, target, attack_range(hireling)) do
        %{
          hireling
          | target_id: target.id,
            attack_target_id: target.id,
            destination: nil,
            path: []
        }
      else
        assign_path(
          %{hireling | target_id: target.id, attack_target_id: target.id},
          navigation_path(state, hireling.position, target.position)
        )
      end

    put_entity(state, updated)
  end

  defp hireling_heal(state, hireling, target) do
    ready? = Map.get(hireling.cooldowns, "hireling_heal", 0) <= state.tick

    cond do
      not in_range?(hireling, target, @hireling_heal_range) ->
        put_entity(
          state,
          assign_path(hireling, navigation_path(state, hireling.position, target.position))
        )

      ready? ->
        state
        |> heal(target.id, 12 + hireling.level * 3)
        |> update_entity(hireling.id, fn current ->
          %{current | cooldowns: Map.put(current.cooldowns, "hireling_heal", state.tick + 40)}
        end)
        |> event(%{
          type: "hireling_action",
          hireling_id: hireling.id,
          action: "heal",
          target_id: target.id
        })

      true ->
        state
    end
  end

  defp most_injured_group_member(state, hireling) do
    state.entities
    |> Map.values()
    |> Enum.filter(fn entity ->
      entity.kind in [:player, :hireling] and
        not entity.dead and
        not entity.spirit and
        same_party?(hireling, entity) and
        entity.hp * 100 < entity.max_hp * 70
    end)
    |> Enum.min_by(&{div(&1.hp * 10_000, &1.max_hp), &1.id}, fn -> nil end)
  end

  defp group_enemy(state, hireling) do
    target_id = group_primary_target_id(state, hireling.group_id)

    case Map.get(state.entities, target_id) do
      %Entity{kind: :npc, dead: false} = target ->
        target

      _ ->
        state.entities
        |> Map.values()
        |> Enum.filter(fn entity ->
          entity.kind == :npc and
            not entity.dead and
            npc_engaged_with_group?(state, entity, hireling.group_id)
        end)
        |> Enum.min_by(& &1.id, fn -> nil end)
    end
  end

  defp group_primary_target_id(state, group_id) when not is_nil(group_id) do
    state.entities
    |> Map.values()
    |> Enum.filter(&(&1.group_id == group_id and &1.kind in [:player, :hireling]))
    |> Enum.sort_by(& &1.id)
    |> Enum.find_value(& &1.target_id)
  end

  defp group_primary_target_id(_state, _group_id), do: nil

  defp npc_engaged_with_group?(state, npc, group_id) when not is_nil(group_id) do
    case Map.get(state.entities, npc.target_id) do
      %Entity{group_id: ^group_id} ->
        true

      _ ->
        Enum.any?(npc.threat, fn {entity_id, _threat} ->
          group_member?(state, entity_id, group_id)
        end)
    end
  end

  defp npc_engaged_with_group?(_state, _npc, _group_id), do: false

  defp group_member?(state, entity_id, group_id) do
    case Map.get(state.entities, entity_id) do
      %Entity{group_id: ^group_id} -> true
      _ -> false
    end
  end

  defp nearest_npc(state, entity) do
    state.entities
    |> Map.values()
    |> Enum.filter(&(&1.kind == :npc and not &1.dead))
    |> Enum.filter(&in_range?(entity, &1, 2_000))
    |> Enum.filter(&line_of_sight?(state, entity, &1))
    |> Enum.min_by(&{distance_squared(entity.position, &1.position), &1.id}, fn -> nil end)
  end

  defp update_attack_chases(state) do
    state.entities
    |> Map.values()
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce(state, fn original, acc ->
      actor = Map.get(acc.entities, original.id, original)
      target = Map.get(acc.entities, combat_target_id(actor))

      cond do
        not combatant?(actor) or is_nil(combat_target_id(actor)) ->
          acc

        not combatant?(target) or not hostile?(actor, target) ->
          put_entity(acc, %{
            actor
            | attack_target_id: nil,
              destination: nil,
              path: []
          })

        in_range?(actor, target, attack_range(actor)) ->
          put_entity(acc, %{actor | destination: nil, path: []})

        true ->
          put_entity(
            acc,
            assign_path(actor, navigation_path(acc, actor.position, target.position))
          )
      end
    end)
  end

  defp discover_areas(state) do
    state.entities
    |> Map.values()
    |> Enum.filter(&(&1.kind == :player and not &1.dead and not &1.spirit))
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce(state, fn original, acc ->
      Enum.reduce(acc.discoverable_areas, acc, fn area, area_acc ->
        player = Map.fetch!(area_acc.entities, original.id)

        if area.id not in player.discovered_areas and
             inside_bounds?(player.position, area.bounds) do
          updated = %{
            player
            | discovered_areas: Enum.sort([area.id | player.discovered_areas])
          }

          area_acc
          |> put_entity(updated)
          |> emit_quest_objective_once(
            player.id,
            player.id,
            area.objective,
            area.target
          )
        else
          area_acc
        end
      end)
    end)
  end

  defp emit_quest_objective_once(state, actor_id, entity_id, objective, target) do
    player = Map.get(state.entities, actor_id)
    objective_key = "#{objective}:#{target}"

    if match?(%Entity{kind: :player}, player) and
         objective_key not in player.quest_objectives do
      updated = %{
        player
        | quest_objectives: Enum.sort([objective_key | player.quest_objectives])
      }

      character_key = player.durable_id || "entity-#{player.id}"

      state
      |> put_entity(updated)
      |> event(%{
        type: "quest_objective",
        event_key: "quest-objective:#{character_key}:#{objective}:#{target}",
        instance_id: state.instance_id,
        character_id: player.durable_id,
        actor_id: player.id,
        entity_id: entity_id,
        objective: objective,
        target: target,
        server_tick: state.tick
      })
    else
      state
    end
  end

  defp move_entities(state) do
    state.entities
    |> Enum.sort_by(fn {id, _entity} -> id end)
    |> Enum.reduce(state, fn {_id, original}, acc ->
      entity = Map.get(acc.entities, original.id, original)

      if entity.destination && not entity.dead &&
           not movement_blocked?(entity, state.tick) do
        moved = move_toward(entity, entity.destination)

        if safe_movement_step?(state, entity.position, moved.position) do
          put_entity(acc, moved)
        else
          acc
          |> put_entity(%{entity | destination: nil, path: []})
          |> event(%{
            type: "navigation_blocked",
            entity_id: entity.id,
            from_x: entity.position.x,
            from_z: entity.position.z,
            attempted_x: moved.position.x,
            attempted_z: moved.position.z,
            server_tick: state.tick
          })
        end
      else
        acc
      end
    end)
  end

  defp safe_movement_step?(state, from, to) do
    inside_bounds?(from, state.bounds) and
      inside_bounds?(to, state.bounds) and
      Geometry.walkable_segment?(from, to, state.obstacles)
  end

  defp move_toward(entity, destination) do
    dx = destination.x - entity.position.x
    dz = destination.z - entity.position.z
    distance = :math.sqrt(dx * dx + dz * dz)

    cond do
      distance <= entity.speed_per_tick ->
        advance_path(%{entity | position: destination})

      distance > 0 ->
        x = entity.position.x + round(dx / distance * entity.speed_per_tick)
        z = entity.position.z + round(dz / distance * entity.speed_per_tick)
        %{entity | position: %{x: x, z: z}}

      true ->
        %{entity | destination: nil}
    end
  end

  defp resolve_basic_attacks(state) do
    state.entities
    |> Enum.sort_by(fn {id, _entity} -> id end)
    |> Enum.reduce(state, fn {_id, actor}, acc ->
      actor = Map.get(acc.entities, actor.id, actor)
      target = Map.get(acc.entities, combat_target_id(actor))

      if ((combatant?(actor) and combatant?(target) and actor.next_attack_tick <= state.tick) &&
            not status_active?(actor, "mezzed", state.tick) &&
            in_range?(actor, target, attack_range(actor))) and
           line_of_sight?(acc, actor, target) do
        {variance, rng_state} = RNG.uniform(acc.rng_state, 3)
        power = 4 + actor.level * 2 + variance

        %{acc | rng_state: rng_state}
        |> update_entity(actor.id, &%{&1 | next_attack_tick: state.tick + @basic_attack_period})
        |> damage(actor, target, power, "basic_attack")
      else
        acc
      end
    end)
  end

  defp damage(state, actor, target, amount, source) do
    state = mark_combat_activity(state, [actor.id, target.id])
    current_target = Map.get(state.entities, target.id, target)
    raw_amount = max(amount, 0)
    applied_amount = mitigated_damage(current_target, raw_amount, state.tick)
    new_hp = max(current_target.hp - applied_amount, 0)
    died? = new_hp == 0 and not current_target.dead

    first_engagement? =
      current_target.kind == :npc and map_size(current_target.threat) == 0 and
        is_nil(current_target.target_id)

    respawn_tick =
      if died? and current_target.kind in [:npc, :hireling] do
        state.tick + (current_target.respawn_delay_ticks || @npc_respawn_ticks)
      else
        current_target.respawn_tick
      end

    updated = %{
      current_target
      | hp: new_hp,
        dead: died? || current_target.dead,
        destination: if(died?, do: nil, else: current_target.destination),
        path: if(died?, do: [], else: current_target.path),
        port_channel: nil,
        statuses: Map.delete(current_target.statuses, "mezzed"),
        target_id:
          cond do
            died? -> nil
            current_target.kind == :npc -> actor.id
            true -> current_target.target_id
          end,
        attack_target_id:
          cond do
            died? -> nil
            current_target.kind == :npc -> actor.id
            true -> current_target.attack_target_id
          end,
        threat:
          if(current_target.kind == :npc,
            do:
              Map.update(
                current_target.threat,
                actor.id,
                applied_amount,
                &(&1 + applied_amount)
              ),
            else: current_target.threat
          ),
        respawn_tick: respawn_tick,
        death_count:
          if(died?, do: current_target.death_count + 1, else: current_target.death_count)
    }

    state =
      state
      |> put_entity(updated)
      |> event(%{
        type: "damage",
        source_id: actor.id,
        target_id: target.id,
        amount: applied_amount,
        raw_amount: raw_amount,
        mitigated_amount: raw_amount - applied_amount,
        hp_before: current_target.hp,
        hp_after: new_hp,
        killed: died?,
        source: source,
        x: current_target.position.x,
        z: current_target.position.z
      })

    state =
      if is_map(current_target.port_channel) do
        event(state, %{
          type: "port_interrupted",
          actor_id: current_target.id,
          reason: "damage"
        })
      else
        state
      end

    cond do
      died? and current_target.kind == :player ->
        player_death(state, updated, actor, source)

      died? and current_target.kind == :npc ->
        state
        |> npc_defeated(updated, actor, source)
        |> death_event(updated, nil, actor, source)

      died? ->
        death_event(state, updated, nil, actor, source)

      first_engagement? ->
        social_call(state, updated.id, actor.id)

      true ->
        state
    end
  end

  defp player_death(state, player, killer, source) do
    {corpse_id, next_network_id} = next_free_network_id(state)
    death_position = player.position
    debt_added = debt_for_level(player.level)

    corpse = %Entity{
      id: corpse_id,
      kind: :corpse,
      name: "#{player.name}'s corpse",
      position: death_position,
      spawn_position: death_position,
      hp: 1,
      max_hp: 1,
      corpse_owner_id: player.id,
      corpse_move_tick: state.tick + @corpse_shrine_ticks,
      speed_per_tick: 0
    }

    spirit = %{
      player
      | dead: false,
        spirit: true,
        hp: 1,
        resource: 0,
        position: state.bind_shrine || state.spawn,
        destination: nil,
        path: [],
        target_id: nil,
        attack_target_id: nil,
        respawn_tick: nil,
        port_channel: nil,
        statuses: %{},
        threat: %{},
        resting: false,
        xp_debt: player.xp_debt + debt_added
    }

    state
    |> Map.put(:next_network_id, next_network_id)
    |> put_entity(spirit)
    |> put_entity(corpse)
    |> death_event(%{spirit | position: death_position}, corpse.id, killer, source)
  end

  defp death_event(state, entity, corpse_id, killer, source) do
    event(state, %{
      type: "death",
      entity_id: entity.id,
      entity_kind: Atom.to_string(entity.kind),
      npc_id: entity.npc_id,
      killer_id: killer && killer.id,
      source: source,
      corpse_x: entity.position.x,
      corpse_z: entity.position.z,
      corpse_id: corpse_id,
      xp_debt: entity.xp_debt,
      server_tick: state.tick
    })
  end

  defp npc_defeated(state, npc, killer, source) do
    eligible =
      state.entities
      |> Map.values()
      |> Enum.filter(fn entity ->
        entity.kind == :player and
          not entity.dead and
          not entity.spirit and
          eligible_for_defeat?(entity, killer) and
          in_position_range?(entity.position, npc.position, 3_000)
      end)
      |> Enum.sort_by(& &1.id)

    kill_id = "#{state.instance_id}:#{npc.id}:#{npc.death_count}:#{state.tick}"

    event(state, %{
      type: "npc_defeated",
      kill_id: kill_id,
      server_tick: state.tick,
      entity_id: npc.id,
      npc_id: npc.npc_id,
      loot_table_id: npc.loot_table_id,
      killer_id: killer.id,
      killer_character_id: killer.durable_id,
      killer_group_id: killer.group_id,
      eligible_entity_ids: Enum.map(eligible, & &1.id),
      eligible_character_ids: eligible |> Enum.map(& &1.durable_id) |> Enum.reject(&is_nil/1),
      coin: npc.coin,
      source: source,
      x: npc.position.x,
      z: npc.position.z,
      ultra_rare: npc.ultra_rare,
      death_count: npc.death_count
    })
  end

  defp heal(state, entity_id, amount, source_id \\ nil, source \\ "healing") do
    case Map.get(state.entities, entity_id) do
      %Entity{} = entity ->
        hp_after = min(entity.hp + max(amount, 0), entity.max_hp)

        state
        |> put_entity(%{entity | hp: hp_after})
        |> event(%{
          type: "healing",
          source_id: source_id,
          target_id: entity.id,
          source: source,
          amount: hp_after - entity.hp,
          hp_before: entity.hp,
          hp_after: hp_after
        })

      _ ->
        state
    end
  end

  defp regenerate_entities(state) do
    state.entities
    |> Map.values()
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce(state, fn entity, acc ->
      current = Map.get(acc.entities, entity.id, entity)
      regenerate_entity(acc, current)
    end)
  end

  defp regenerate_entity(state, %Entity{kind: kind} = entity)
       when kind in [:player, :hireling] do
    cond do
      entity.dead or entity.spirit or not recovery_needed?(entity) ->
        put_resting(state, entity, false)

      entity_in_combat?(state, entity) or
          state.tick < regeneration_available_tick(entity) ->
        put_resting(state, entity, false)

      resting_position?(entity) ->
        regenerate_entity(
          state,
          entity,
          "resting",
          @rest_regen_period_ticks,
          true
        )

      entity.resource < entity.max_resource ->
        regenerate_entity(
          state,
          entity,
          "travel",
          @travel_resource_regen_period_ticks,
          false
        )

      true ->
        put_resting(state, entity, false)
    end
  end

  defp regenerate_entity(state, _entity), do: state

  defp regenerate_entity(state, entity, mode, period, restore_hp?) do
    resting? = mode == "resting"

    if regeneration_due?(state, entity, period) do
      hp_gain =
        if restore_hp? do
          min(entity.max_hp - entity.hp, max(div(entity.max_hp + 99, 100), 1))
        else
          0
        end

      resource_gain =
        min(
          entity.max_resource - entity.resource,
          max(div(entity.max_resource + 99, 100), 1)
        )

      updated = %{
        entity
        | hp: entity.hp + hp_gain,
          resource: entity.resource + resource_gain,
          last_regen_tick: state.tick,
          resting:
            resting? and
              (entity.hp + hp_gain < entity.max_hp or
                 entity.resource + resource_gain < entity.max_resource)
      }

      state
      |> put_entity(updated)
      |> event(%{
        type: "regeneration",
        entity_id: entity.id,
        entity_kind: Atom.to_string(entity.kind),
        mode: mode,
        hp_restored: hp_gain,
        resource_restored: resource_gain,
        hp_after: updated.hp,
        resource_after: updated.resource,
        server_tick: state.tick
      })
    else
      put_resting(state, entity, resting?)
    end
  end

  defp regeneration_due?(state, entity, period) do
    due_tick =
      cond do
        is_integer(entity.last_regen_tick) ->
          max(
            entity.last_regen_tick + period,
            regeneration_available_tick(entity)
          )

        is_integer(entity.last_combat_tick) ->
          regeneration_available_tick(entity)

        true ->
          period
      end

    state.tick >= due_tick
  end

  defp regeneration_available_tick(%Entity{last_combat_tick: tick}) when is_integer(tick) do
    tick + @out_of_combat_regen_delay_ticks
  end

  defp regeneration_available_tick(_entity), do: 0

  defp recovery_needed?(entity) do
    entity.hp < entity.max_hp or entity.resource < entity.max_resource
  end

  defp resting_position?(entity) do
    is_nil(entity.destination) and entity.path == [] and is_nil(entity.port_channel)
  end

  defp put_resting(state, %Entity{resting: resting?}, resting?), do: state

  defp put_resting(state, entity, resting?) do
    put_entity(state, %{entity | resting: resting?})
  end

  defp respawn_entities(state) do
    state.entities
    |> Map.values()
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce(state, fn entity, acc ->
      respawn? =
        entity.dead and is_integer(entity.respawn_tick) and entity.respawn_tick <= state.tick

      if respawn? do
        position = entity.spawn_position || entity.position

        updated = %{
          entity
          | dead: false,
            hp: entity.max_hp,
            resource: entity.max_resource,
            position: position,
            destination: nil,
            path: [],
            target_id: nil,
            attack_target_id: nil,
            respawn_tick: nil,
            statuses: %{},
            threat: %{},
            resting: false,
            patrol_index: 0
        }

        acc
        |> put_entity(updated)
        |> event(%{
          type: "respawn",
          entity_id: entity.id,
          entity_kind: Atom.to_string(entity.kind),
          x: position.x,
          z: position.z,
          death_count: entity.death_count
        })
      else
        acc
      end
    end)
  end

  defp move_expired_corpses(state) do
    state.entities
    |> Enum.sort_by(fn {id, _entity} -> id end)
    |> Enum.reduce(state, fn {_id, entity}, acc ->
      if entity.kind == :corpse and is_integer(entity.corpse_move_tick) and
           entity.corpse_move_tick <= state.tick and
           entity.position != (state.bind_shrine || state.spawn) do
        moved = %{
          entity
          | position: state.bind_shrine || state.spawn,
            spawn_position: state.bind_shrine || state.spawn,
            corpse_move_tick: nil
        }

        acc
        |> put_entity(moved)
        |> event(%{
          type: "corpse_moved_to_shrine",
          corpse_id: entity.id,
          owner_id: entity.corpse_owner_id
        })
      else
        acc
      end
    end)
  end

  defp add_status(state, entity_id, status, expires_at) do
    case Map.get(state.entities, entity_id) do
      %Entity{dead: false} = entity ->
        state
        |> put_entity(%{entity | statuses: Map.put(entity.statuses, status, expires_at)})
        |> event(%{
          type: "status_applied",
          entity_id: entity.id,
          status: status,
          expires_at: expires_at
        })

      _ ->
        state
    end
  end

  defp movement_blocked?(entity, tick) do
    is_map(entity.port_channel) or
      Enum.any?(["mezzed", "stunned", "rooted"], &status_active?(entity, &1, tick))
  end

  defp status_active?(entity, status, tick) do
    Map.get(entity.statuses, status, 0) > tick
  end

  defp cooldown_ready?(entity, ability_id, tick) do
    Map.get(entity.cooldowns, ability_id, 0) <= tick
  end

  defp maybe_mark_ability_combat(state, actor, target, %{"effect" => effect})
       when effect in [
              "damage",
              "interrupt",
              "damage_stun",
              "damage_root",
              "area_damage",
              "mez",
              "lull",
              "taunt"
            ] do
    mark_combat_activity(state, [actor.id, target.id])
  end

  defp maybe_mark_ability_combat(state, _actor, _target, _ability), do: state

  defp mark_combat_activity(state, entity_ids) do
    entity_ids
    |> Enum.uniq()
    |> Enum.reduce(state, fn entity_id, acc ->
      update_entity(acc, entity_id, fn entity ->
        if entity.kind in [:player, :hireling] do
          %{entity | last_combat_tick: state.tick, resting: false}
        else
          entity
        end
      end)
    end)
  end

  defp entity_in_combat?(state, entity) do
    combatant?(entity) and
      Enum.any?(state.entities, fn {_id, candidate} ->
        candidate.id != entity.id and
          combatant?(candidate) and
          hostile_pair?(entity, candidate) and
          (combat_target_id(entity) == candidate.id or
             combat_target_id(candidate) == entity.id or
             Map.has_key?(entity.threat, candidate.id) or
             Map.has_key?(candidate.threat, entity.id))
      end)
  end

  defp hostile_pair?(left, right), do: hostile?(left, right) or hostile?(right, left)

  defp interrupt_port(state, entity_id, reason) do
    case Map.get(state.entities, entity_id) do
      %Entity{port_channel: port_channel} when is_map(port_channel) ->
        state
        |> update_entity(entity_id, &%{&1 | port_channel: nil})
        |> event(%{type: "port_interrupted", actor_id: entity_id, reason: reason})

      _ ->
        state
    end
  end

  defp valid_ability_target?(%{"effect" => "resurrect"}, _actor, target) do
    target.kind == :corpse or target.dead
  end

  defp valid_ability_target?(%{"effect" => effect}, actor, target)
       when effect in ["heal", "heal_over_time", "restore_resource", "guard", "cleanse"] do
    target.kind in [:player, :hireling] and same_party?(actor, target) and not target.spirit
  end

  defp valid_ability_target?(%{"effect" => effect}, actor, target)
       when effect in [
              "damage",
              "interrupt",
              "damage_stun",
              "damage_root",
              "area_damage",
              "mez",
              "lull",
              "taunt"
            ] do
    combatant?(actor) and combatant?(target) and hostile?(actor, target)
  end

  defp valid_ability_target?(_ability, actor, target), do: actor.id == target.id

  defp hostile?(
         %Entity{kind: kind},
         %Entity{kind: :npc, aggressive: true}
       )
       when kind in [:player, :hireling],
       do: true

  defp hostile?(%Entity{kind: :npc, aggressive: true}, %Entity{kind: target_kind})
       when target_kind in [:player, :hireling],
       do: true

  defp hostile?(_actor, _target), do: false

  defp combatant?(%Entity{} = entity) do
    entity.kind in [:player, :npc, :hireling] and not entity.dead and not entity.spirit
  end

  defp combatant?(_entity), do: false

  defp selectable?(actor, target) do
    actor.kind in [:player, :hireling] and
      not actor.dead and
      not actor.spirit and
      (combatant?(target) or target.kind in [:corpse, :loot, :anchor])
  end

  defp combat_target_id(%Entity{kind: :player} = entity), do: entity.attack_target_id

  defp combat_target_id(%Entity{} = entity) do
    entity.attack_target_id || entity.target_id
  end

  defp combat_target_id(_entity), do: nil

  defp valid_hostile_target?(%Entity{} = entity) do
    entity.kind in [:player, :hireling] and not entity.dead and not entity.spirit
  end

  defp valid_hostile_target?(_entity), do: false

  defp same_party?(left, right) do
    left.id == right.id or
      (not is_nil(left.group_id) and left.group_id == right.group_id)
  end

  defp within_leash?(npc, target) do
    is_nil(npc.spawn_position) or
      in_position_range?(npc.spawn_position, target.position, npc.leash_radius)
  end

  defp in_position_range?(left, right, range) do
    distance_squared(left, right) <= range * range
  end

  defp inside_bounds?(position, bounds) do
    position.x >= bounds.min_x and position.x <= bounds.max_x and
      position.z >= bounds.min_z and position.z <= bounds.max_z
  end

  defp line_of_sight?(state, left, right) do
    Geometry.line_of_sight?(left.position, right.position, state.obstacles)
  end

  defp navigation_path(state, from, to) do
    case Navigation.path(from, to, state.obstacles, state.bounds) do
      {:ok, path} -> path
      {:error, _reason} -> []
    end
  end

  defp in_range?(left, right, range) do
    distance_squared(left.position, right.position) <= range * range
  end

  defp distance_squared(left, right) do
    dx = left.x - right.x
    dz = left.z - right.z
    dx * dx + dz * dz
  end

  defp mitigated_damage(entity, amount, tick) do
    cond do
      status_active?(entity, "evade", tick) -> div(amount, 2)
      status_active?(entity, "fortify", tick) -> div(amount, 2)
      status_active?(entity, "guard", tick) -> div(amount * 3, 4)
      true -> amount
    end
  end

  defp eligible_for_defeat?(entity, killer) do
    entity.id == killer.id or
      (not is_nil(killer.group_id) and entity.group_id == killer.group_id)
  end

  defp resource_cost(ability), do: Map.get(ability, "resource_cost", 0)

  defp commit_ability(entity, ability, tick) do
    %{
      entity
      | resource: max(entity.resource - resource_cost(ability), 0),
        cooldowns: Map.put(entity.cooldowns, ability["id"], tick + ability["cooldown_ticks"])
    }
  end

  @doc """
  Returns the 5% current-level XP debt charged on death.

  The compact vertical slice uses a deliberately explicit `1_000 * level`
  requirement so debt remains stable across deterministic replays.
  """
  @spec debt_for_level(pos_integer()) :: pos_integer()
  def debt_for_level(level) when is_integer(level) and level > 0, do: level * 50

  defp remaining_debt(debt, cleared_percent) do
    div(max(debt, 0) * (100 - cleared_percent) + 99, 100)
  end

  defp next_free_network_id(state) do
    next_free_network_id(state.entities, state.next_network_id)
  end

  defp next_free_network_id(entities, candidate) do
    if Map.has_key?(entities, candidate) do
      next_free_network_id(entities, candidate + 1)
    else
      {candidate, candidate + 1}
    end
  end

  defp attack_range(%Entity{kind: :npc}), do: @melee_range

  defp attack_range(%Entity{class_id: class_id})
       when class_id in ["ranger", "wizard", "enchanter"] do
    1_400
  end

  defp attack_range(_entity), do: @melee_range

  defp living_entity(state, entity_id) do
    case Map.get(state.entities, entity_id) do
      %Entity{dead: false} = entity -> {:ok, entity}
      _ -> :error
    end
  end

  defp destination(payload, bounds) do
    x = payload_integer(payload, "x")
    z = payload_integer(payload, "z")

    cond do
      not is_integer(x) or not is_integer(z) ->
        {:error, :invalid_coordinates}

      x < bounds.min_x or x > bounds.max_x or
        z < bounds.min_z or z > bounds.max_z ->
        {:error, :outside_bounds}

      true ->
        {:ok, %{x: x, z: z}}
    end
  end

  defp ground_point(payload, bounds) do
    x = payload_integer(payload, "x")
    z = payload_integer(payload, "z")

    if is_integer(x) and is_integer(z) and
         x >= bounds.min_x and x <= bounds.max_x and
         z >= bounds.min_z and z <= bounds.max_z do
      {:ok, %{x: x, z: z}}
    else
      :error
    end
  end

  defp payload_integer(payload, key) do
    case Map.get(payload, key) || Map.get(payload, String.to_existing_atom(key)) do
      value when is_integer(value) -> value
      value when is_binary(value) -> parse_integer(value)
      _ -> nil
    end
  rescue
    ArgumentError -> Map.get(payload, key)
  end

  defp parse_integer(value) do
    case Integer.parse(value) do
      {integer, ""} when integer >= 0 -> integer
      _ -> nil
    end
  end

  defp payload_string(payload, key) do
    case Map.get(payload, key) || Map.get(payload, String.to_existing_atom(key)) do
      value when is_binary(value) -> value
      _ -> nil
    end
  rescue
    ArgumentError -> Map.get(payload, key)
  end

  defp update_entity(state, entity_id, function) do
    case Map.fetch(state.entities, entity_id) do
      {:ok, entity} -> put_entity(state, function.(entity))
      :error -> state
    end
  end

  defp put_entity(state, entity) do
    %{state | entities: Map.put(state.entities, entity.id, entity)}
  end

  defp assign_path(entity, [destination | remaining]) do
    %{entity | destination: destination, path: remaining}
  end

  defp assign_path(entity, []), do: %{entity | destination: nil, path: []}

  defp advance_path(%Entity{path: [next | remaining]} = entity) do
    %{entity | destination: next, path: remaining}
  end

  defp advance_path(entity), do: %{entity | destination: nil, path: []}

  defp reject(state, command, reason) do
    event(state, %{
      type: "command_result",
      actor_id: command.actor_id,
      client_seq: command.client_seq,
      result: "rejected",
      reason: Atom.to_string(reason)
    })
  end

  defp accept(state, command, metadata \\ %{}) do
    event(
      state,
      Map.merge(
        %{
          type: "command_result",
          actor_id: command.actor_id,
          client_seq: command.client_seq,
          command: Atom.to_string(command.type),
          result: "accepted",
          server_tick: state.tick
        },
        metadata
      )
    )
  end

  defp normalize_hireling_order("crowd-control"), do: "crowd_control"
  defp normalize_hireling_order(order), do: order

  defp event(state, event), do: %{state | events: [event | state.events]}
end
