defmodule Grimmorts.CharactersFixtures do
  @moduledoc """
  Test helpers for account-scoped character rosters.
  """

  alias Grimmorts.Characters

  def unique_character_name do
    "Hero#{System.unique_integer([:positive, :monotonic])}"
  end

  def valid_character_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      name: unique_character_name(),
      class_key: "vanguard"
    })
  end

  def character_fixture(scope, attrs \\ %{}) do
    {:ok, character} =
      scope
      |> Characters.create_character(valid_character_attributes(attrs))

    character
  end
end
