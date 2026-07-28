defmodule Grimmorts.World.Checkpoints do
  @moduledoc """
  Persists low-frequency, authoritative character checkpoints.

  Valuable economy state remains in its transactional contexts. This boundary
  stores position/progression on the character and volatile combat resources
  in the zone assignment, fenced by the latest server tick.
  """

  import Ecto.Query, warn: false

  alias Grimmorts.Characters.Character
  alias Grimmorts.Repo
  alias Grimmorts.World.ZoneAssignment

  @spec load(Ecto.UUID.t()) :: map()
  def load(character_id) when is_binary(character_id) do
    case Repo.get_by(ZoneAssignment, character_id: character_id) do
      %ZoneAssignment{checkpoint: checkpoint} when is_map(checkpoint) -> checkpoint
      _assignment -> %{}
    end
  end

  @spec persist(Ecto.UUID.t(), String.t(), String.t(), map(), String.t()) ::
          {:ok, term()} | {:error, term()}
  def persist(character_id, zone_key, instance_id, entity, status)
      when is_binary(character_id) and is_binary(zone_key) and is_binary(instance_id) and
             is_map(entity) and status in ["active", "offline"] do
    Repo.transact(fn ->
      with %Character{} = character <- lock_character(character_id),
           assignment <- lock_assignment(character_id),
           :ok <- accept_tick(assignment, entity.server_tick),
           {:ok, character} <- persist_character(character, zone_key, entity),
           {:ok, assignment} <-
             persist_assignment(
               assignment,
               character.id,
               zone_key,
               instance_id,
               entity,
               status
             ) do
        {:ok, %{character: character, assignment: assignment}}
      else
        nil -> {:error, :character_not_found}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  defp lock_character(character_id) do
    Repo.one(
      from(character in Character,
        where: character.id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_assignment(character_id) do
    Repo.one(
      from(assignment in ZoneAssignment,
        where: assignment.character_id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp accept_tick(nil, _server_tick), do: :ok

  defp accept_tick(%ZoneAssignment{checkpoint: checkpoint}, server_tick) do
    previous_tick = checkpoint["server_tick"] || checkpoint[:server_tick] || 0
    if server_tick >= previous_tick, do: :ok, else: {:error, :stale_checkpoint}
  end

  defp persist_character(character, zone_key, entity) do
    character
    |> Character.checkpoint_changeset(%{
      zone_key: zone_key,
      position_x: entity.x,
      position_y: 0,
      position_z: entity.z,
      experience: Map.get(entity, :xp, character.experience),
      experience_debt: Map.get(entity, :xp_debt, character.experience_debt),
      unlocked_anchors: Map.get(entity, :unlocked_anchors, character.unlocked_anchors)
    })
    |> Repo.update()
  end

  defp persist_assignment(
         assignment,
         character_id,
         zone_key,
         instance_id,
         entity,
         status
       ) do
    now = DateTime.utc_now(:microsecond)

    checkpoint = %{
      "server_tick" => entity.server_tick,
      "hp" => entity.hp,
      "max_hp" => entity.max_hp,
      "resource" => entity.resource,
      "max_resource" => entity.max_resource,
      "spirit" => Map.get(entity, :spirit, false),
      "corpse" => checkpoint_corpse(Map.get(entity, :corpse))
    }

    (assignment || %ZoneAssignment{character_id: character_id})
    |> ZoneAssignment.changeset(%{
      zone_key: zone_key,
      zone_instance_key: instance_id,
      fencing_generation: assignment_generation(assignment),
      status: status,
      checkpoint: checkpoint,
      checkpointed_at: now
    })
    |> Repo.insert_or_update()
  end

  defp assignment_generation(nil), do: 1
  defp assignment_generation(assignment), do: assignment.fencing_generation

  defp checkpoint_corpse(nil), do: nil

  defp checkpoint_corpse(corpse) when is_map(corpse) do
    %{
      "x" => Map.get(corpse, :x) || Map.get(corpse, "x"),
      "z" => Map.get(corpse, :z) || Map.get(corpse, "z"),
      "remaining_ticks" => Map.get(corpse, :remaining_ticks) || Map.get(corpse, "remaining_ticks")
    }
  end
end
