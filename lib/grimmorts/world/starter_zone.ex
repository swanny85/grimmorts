defmodule Grimmorts.World.StarterZone do
  @moduledoc """
  Builds the authoritative state for the first Gloamreach public instance.
  """

  alias Grimmorts.Content
  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Entity
  alias Grimmorts.Simulation.State

  @spec build(String.t()) :: State.t()
  def build(instance_id) do
    zone = Content.fetch!("zone", "gloamreach")
    bounds = zone["bounds"]
    spawn = atom_position(zone["spawn"])
    bind_shrine = atom_position(zone["bind_shrine"])

    anchors =
      Map.new(zone["port_anchors"], fn anchor ->
        {anchor["id"], %{x: anchor["x"], z: anchor["z"]}}
      end)

    obstacles =
      Enum.map(zone["visibility_obstacles"] || [], fn obstacle ->
        %{
          min_x: obstacle["min_x"],
          max_x: obstacle["max_x"],
          min_z: obstacle["min_z"],
          max_z: obstacle["max_z"]
        }
      end)

    discoverable_areas =
      Enum.map(zone["discoverable_areas"] || [], fn area ->
        area_bounds = area["bounds"]

        %{
          id: area["id"],
          name: area["name"],
          objective: area["objective"],
          target: area["target"],
          bounds: %{
            min_x: area_bounds["min_x"],
            max_x: area_bounds["max_x"],
            min_z: area_bounds["min_z"],
            max_z: area_bounds["max_z"]
          }
        }
      end)

    state = %State{
      zone_id: zone["id"],
      instance_id: instance_id,
      content_version: Content.version(),
      bounds: %{
        min_x: bounds["min_x"],
        max_x: bounds["max_x"],
        min_z: bounds["min_z"],
        max_z: bounds["max_z"]
      },
      spawn: spawn,
      bind_shrine: bind_shrine,
      anchors: anchors,
      obstacles: obstacles,
      discoverable_areas: discoverable_areas
    }

    state =
      spawn_specs()
      |> Enum.reduce(state, fn spec, acc ->
        definition = Content.fetch!("npcs", spec["npc_id"])
        position = %{x: spec["x"], z: spec["z"]}

        entity = %Entity{
          id: spec["entity_id"],
          kind: :npc,
          name: definition["name"],
          npc_id: definition["id"],
          loot_table_id: definition["loot_table_id"],
          interaction_id: definition["interaction_id"],
          level: definition["level"],
          position: position,
          spawn_position: position,
          hp: definition["max_hp"],
          max_hp: definition["max_hp"],
          resource: 100,
          max_resource: 100,
          speed_per_tick: 3,
          aggressive: definition["aggressive"],
          assist_group: spec["assist_group"] || definition["assist_group"],
          patrol_points: Enum.map(spec["patrol"], &atom_position/1),
          respawn_delay_ticks: spec["respawn_ticks"],
          aggro_radius: Map.get(definition, "aggro_radius", 1_200),
          assist_radius: Map.get(definition, "assist_radius", 1_600),
          leash_radius: Map.get(definition, "leash_radius", 4_000),
          ultra_rare: Map.get(definition, "ultra_rare", false),
          coin: definition["coin"]
        }

        Simulation.add_entity(acc, entity)
      end)

    zone["port_anchors"]
    |> Enum.filter(&Map.get(&1, "unlockable", false))
    |> Enum.reduce(state, fn anchor, acc ->
      position = atom_position(anchor)

      Simulation.add_entity(acc, %Entity{
        id: anchor["entity_id"],
        kind: :anchor,
        name: anchor["name"],
        anchor_id: anchor["id"],
        interaction_id: anchor["interaction_id"],
        position: position,
        spawn_position: position,
        hp: 1,
        max_hp: 1,
        resource: 0,
        max_resource: 0
      })
    end)
  end

  @spec player(non_neg_integer(), map()) :: Entity.t()
  def player(network_id, attrs) do
    position = Map.get(attrs, :position, %{x: 0, z: 29_200})
    level = Map.get(attrs, :level, 1)
    max_hp = 100 + (level - 1) * 22
    dead? = Map.get(attrs, :dead, false)

    %Entity{
      id: network_id,
      durable_id: Map.get(attrs, :durable_id),
      kind: :player,
      name: Map.get(attrs, :name, "Wayfarer"),
      class_id: Map.get(attrs, :class_id, "vanguard"),
      group_id: Map.get(attrs, :group_id),
      level: level,
      position: position,
      spawn_position: position,
      hp: checkpoint_value(attrs, :hp, max_hp, if(dead?, do: 0, else: 1), max_hp),
      max_hp: max_hp,
      resource: checkpoint_value(attrs, :resource, 100, 0, 100),
      max_resource: 100,
      speed_per_tick: 3,
      xp: Map.get(attrs, :xp, 0),
      xp_debt: Map.get(attrs, :xp_debt, 0),
      dead: dead?,
      spirit: Map.get(attrs, :spirit, false),
      cooldowns: Map.get(attrs, :cooldowns, %{}),
      statuses: Map.get(attrs, :statuses, %{}),
      next_attack_tick: Map.get(attrs, :next_attack_tick, 0),
      last_combat_tick: Map.get(attrs, :last_combat_tick),
      last_regen_tick: Map.get(attrs, :last_regen_tick),
      resting: Map.get(attrs, :resting, false),
      discovered_areas: Map.get(attrs, :discovered_areas, []),
      quest_objectives: Map.get(attrs, :quest_objectives, []),
      unlocked_anchors: Map.get(attrs, :unlocked_anchors, ["lanternwatch"])
    }
  end

  @spec hireling(non_neg_integer(), map()) :: Entity.t()
  def hireling(network_id, attrs) do
    player(network_id, attrs)
    |> Map.put(:kind, :hireling)
    |> Map.put(:commander_id, Map.fetch!(attrs, :commander_id))
    |> Map.put(:role, role_for_class(Map.get(attrs, :class_id, "vanguard")))
    |> Map.put(:ai_order, Map.get(attrs, :ai_order, "follow"))
  end

  defp atom_position(position), do: %{x: position["x"], z: position["z"]}

  defp checkpoint_value(attrs, key, default, minimum, maximum) do
    case Map.get(attrs, key) do
      value when is_integer(value) -> value |> max(minimum) |> min(maximum)
      _value -> default
    end
  end

  defp spawn_specs do
    Content.list("camps")
    |> Enum.flat_map(fn camp ->
      Enum.map(camp["spawns"], fn spawn ->
        spawn
        |> Map.put("assist_group", camp["assist_group"])
        |> Map.put("respawn_ticks", camp["respawn_ticks"])
      end)
    end)
    |> Enum.sort_by(& &1["entity_id"])
  end

  defp role_for_class("vanguard"), do: "tank"
  defp role_for_class("cleric"), do: "healer"
  defp role_for_class("enchanter"), do: "crowd_control"
  defp role_for_class(class_id) when class_id in ["ranger", "wizard"], do: "ranged_dps"
  defp role_for_class(_class_id), do: "melee_dps"
end
