defmodule Grimmorts.GameBootstrap do
  @moduledoc """
  Assembles the durable state a gameplay client needs before joining a zone.

  Transport-specific controllers serialize this state independently so browser
  and native clients share one account-scoped query boundary.
  """

  alias Grimmorts.{
    Characters,
    GameSession,
    Groups,
    Inventory,
    Loot,
    Quests,
    World
  }

  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters.Character

  @spec for_selected_character(Scope.t()) :: {:ok, map()} | {:error, :character_required}
  def for_selected_character(%Scope{} = scope) do
    case Characters.get_selected_character(scope) do
      %Character{} = character -> {:ok, for_character(scope, character)}
      nil -> {:error, :character_required}
    end
  end

  @spec for_character(Scope.t(), Character.t()) :: map()
  def for_character(%Scope{} = scope, %Character{} = character) do
    party = Groups.get_party_for_character(scope, character.id)

    %{
      character: character,
      party: party,
      hireling_entity_ids:
        if(party, do: World.hireling_entity_ids(party.id, character.id), else: %{}),
      recruiter: Groups.recruiter_state(scope, character.id),
      inventory_slots: Inventory.list_slots(scope, character.id),
      quest_progress: Quests.list_progress(scope, character.id),
      pending_loot: Loot.list_pending_allocations(scope, character.id),
      public_loot: World.list_public_drops(character, party && party.id),
      zone_assignment: World.get_assignment(scope, character.id),
      protocol_version: GameSession.protocol_version(),
      server_time: DateTime.utc_now(:microsecond)
    }
  end
end
