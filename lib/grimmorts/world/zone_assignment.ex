defmodule Grimmorts.World.ZoneAssignment do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character

  @statuses ~w(assigned active transferring offline)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "zone_assignments" do
    belongs_to :character, Character

    field :zone_key, :string
    field :zone_instance_key, :string
    field :fencing_generation, :integer, default: 1
    field :status, :string, default: "assigned"
    field :checkpoint, :map, default: %{}
    field :checkpointed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(assignment, attrs) do
    assignment
    |> cast(attrs, [
      :zone_key,
      :zone_instance_key,
      :fencing_generation,
      :status,
      :checkpoint,
      :checkpointed_at
    ])
    |> validate_required([
      :character_id,
      :zone_key,
      :zone_instance_key,
      :fencing_generation,
      :status,
      :checkpoint
    ])
    |> validate_number(:fencing_generation, greater_than: 0)
    |> validate_inclusion(:status, @statuses)
    |> foreign_key_constraint(:character_id)
    |> unique_constraint(:character_id)
    |> check_constraint(:fencing_generation, name: :zone_assignments_generation_positive)
    |> check_constraint(:status, name: :zone_assignments_valid_status)
  end
end
