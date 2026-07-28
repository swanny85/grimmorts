defmodule Grimmorts.Inventory.ItemInstance do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "item_instances" do
    belongs_to :character, Character

    field :template_key, :string
    field :quantity, :integer, default: 1
    field :durability, :integer
    field :container_capacity, :integer
    field :metadata, :map, default: %{}

    timestamps(type: :utc_datetime_usec)
  end

  def internal_changeset(item, attrs) do
    item
    |> cast(attrs, [:template_key, :quantity, :durability, :container_capacity, :metadata])
    |> validate_required([:template_key, :quantity, :metadata])
    |> validate_number(:quantity, greater_than: 0)
    |> validate_number(:durability, greater_than_or_equal_to: 0)
    |> validate_number(:container_capacity, greater_than: 0)
    |> foreign_key_constraint(:character_id)
    |> check_constraint(:quantity, name: :item_instances_quantity_positive)
    |> check_constraint(:container_capacity, name: :item_instances_container_capacity)
  end
end
