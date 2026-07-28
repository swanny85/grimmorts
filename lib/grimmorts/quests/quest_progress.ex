defmodule Grimmorts.Quests.QuestProgress do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character

  @statuses ~w(active completed abandoned)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "quest_progress" do
    belongs_to :character, Character

    field :quest_key, :string
    field :status, :string, default: "active"
    field :objectives, :map, default: %{}
    field :completed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(progress, attrs) do
    progress
    |> cast(attrs, [:quest_key, :status, :objectives, :completed_at])
    |> validate_required([:quest_key, :status, :objectives])
    |> validate_inclusion(:status, @statuses)
    |> foreign_key_constraint(:character_id)
    |> unique_constraint([:character_id, :quest_key])
    |> check_constraint(:status, name: :quest_progress_valid_status)
  end
end
