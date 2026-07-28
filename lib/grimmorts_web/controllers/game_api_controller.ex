defmodule GrimmortsWeb.GameApiController do
  use GrimmortsWeb, :controller

  alias Grimmorts.{
    Characters,
    GameBootstrap,
    Groups,
    Inventory,
    Loot,
    World
  }

  alias Grimmorts.Characters.Character
  alias Grimmorts.Realtime.SessionRegistry
  alias GrimmortsWeb.GameApiJSON

  def show(conn, _params) do
    with {:ok, state} <-
           GameBootstrap.for_selected_character(conn.assigns.current_scope) do
      json(conn, GameApiJSON.bootstrap(state))
    else
      {:error, :character_required} -> error(conn, :conflict, :character_required)
    end
  end

  def move_item(conn, %{"id" => item_id, "destination" => destination})
      when is_map(destination) do
    with %Character{} = character <- selected_character(conn),
         {:ok, slot} <-
           Inventory.move_item(
             conn.assigns.current_scope,
             character.id,
             item_id,
             destination
           ) do
      json(conn, GameApiJSON.item_moved(slot))
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def move_item(conn, _params), do: error(conn, :unprocessable_entity, :destination_required)

  def recruiter(conn, _params) do
    with %Character{} = character <- selected_character(conn) do
      state = Groups.recruiter_state(conn.assigns.current_scope, character.id)
      json(conn, GameApiJSON.recruiter(state))
    else
      nil -> error(conn, :conflict, :character_required)
    end
  end

  def recruit_hireling(conn, %{"catalog_id" => catalog_id}) when is_binary(catalog_id) do
    with %Character{} = character <- selected_character(conn),
         {:ok, result} <-
           Groups.recruit(conn.assigns.current_scope, character.id, catalog_id),
         {:ok, entity_ids} <-
           World.sync_party_hirelings(result.party.id, character.id) do
      SessionRegistry.notify(character.id, :party_membership_changed)

      conn
      |> put_status(:created)
      |> json(
        GameApiJSON.hireling_recruited(
          result,
          Map.get(entity_ids, result.contract.id)
        )
      )
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def recruit_hireling(conn, _params) do
    error(conn, :unprocessable_entity, :catalog_id_required)
  end

  def dismiss_hireling(conn, %{"id" => contract_id}) do
    with %Character{} = character <- selected_character(conn),
         {:ok, contract} <-
           Groups.dismiss_hireling(
             conn.assigns.current_scope,
             character.id,
             contract_id
           ),
         {:ok, _entity_ids} <-
           World.sync_party_hirelings(contract.party_id, character.id) do
      json(conn, GameApiJSON.hireling_dismissed(contract))
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def loot_decision(conn, %{"id" => allocation_id, "decision" => decision})
      when decision in ["taken", "released"] do
    with %Character{} = character <- selected_character(conn),
         {:ok, result} <-
           Loot.decide(
             conn.assigns.current_scope,
             character.id,
             allocation_id,
             decision
           ) do
      json(conn, GameApiJSON.loot_decision(result))
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def loot_decision(conn, _params), do: error(conn, :unprocessable_entity, :invalid_decision)

  def claim_public_loot(conn, %{"id" => drop_id}) do
    with %Character{} = character <- selected_character(conn),
         {:ok, drop} <- Loot.get_public_drop(drop_id),
         {:ok, qualification} <- World.loot_claim_qualification(character, drop),
         {:ok, claimed} <-
           Loot.claim_public_drop(
             conn.assigns.current_scope,
             character.id,
             drop.id,
             qualification
           ) do
      json(conn, GameApiJSON.public_loot_claimed(claimed))
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def drop_bag(conn, %{"id" => bag_id}) do
    with %Character{} = character <- selected_character(conn),
         {:ok, drop} <-
           World.drop_bag(
             conn.assigns.current_scope,
             character.id,
             bag_id
           ) do
      conn
      |> put_status(:created)
      |> json(GameApiJSON.bag_drop(drop))
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def destroy_bag(conn, %{"id" => bag_id, "confirmation" => confirmation}) do
    with %Character{} = character <- selected_character(conn),
         {:ok, deleted_bag} <-
           Inventory.destroy_bag(
             conn.assigns.current_scope,
             character.id,
             bag_id,
             confirmation
           ) do
      json(conn, GameApiJSON.bag_destroyed(deleted_bag))
    else
      nil -> error(conn, :conflict, :character_required)
      {:error, reason} -> context_error(conn, reason)
    end
  end

  def destroy_bag(conn, %{"id" => bag_id}) do
    with %Character{} = character <- selected_character(conn) do
      case Inventory.destroy_bag(conn.assigns.current_scope, character.id, bag_id) do
        {:error, reason} -> context_error(conn, reason)
      end
    else
      nil -> error(conn, :conflict, :character_required)
    end
  end

  defp selected_character(conn) do
    Characters.get_selected_character(conn.assigns.current_scope)
  end

  defp context_error(conn, {:confirmation_required, confirmation}) do
    error(conn, :unprocessable_entity, :confirmation_required, %{
      confirmation: confirmation
    })
  end

  defp context_error(conn, reason)
       when reason in [
              :allocation_not_found,
              :bag_not_found,
              :bag_not_found_or_not_equipped,
              :drop_not_found,
              :hireling_not_found,
              :item_not_found
            ],
       do: error(conn, :not_found, reason)

  defp context_error(conn, reason)
       when reason in [
              :already_claimed,
              :already_decided,
              :destination_occupied,
              :item_already_placed,
              :party_full,
              :role_filled
            ],
       do: error(conn, :conflict, reason)

  defp context_error(conn, reason)
       when reason in [:character_not_active, :not_party_leader, :not_qualified, :owner_locked],
       do: error(conn, :forbidden, reason)

  defp context_error(conn, reason), do: error(conn, :unprocessable_entity, reason)

  defp error(conn, status, code, details \\ %{}) do
    conn
    |> put_status(status)
    |> json(GameApiJSON.error(code, details))
  end
end
