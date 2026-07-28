defmodule Grimmorts.Inventory.InventorySlot do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Inventory.ItemInstance

  @locations ~w(equipment bag inventory bag_content)
  @equipment_slots ~w(head face neck shoulders chest back arms wrists hands waist legs feet primary secondary ranged charm)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "inventory_slots" do
    belongs_to :character, Character
    belongs_to :item_instance, ItemInstance
    belongs_to :container_item, ItemInstance

    field :location, :string
    field :slot_index, :integer
    field :equipment_slot, :string

    timestamps(type: :utc_datetime_usec)
  end

  def equipment_slots, do: @equipment_slots

  def internal_changeset(slot, attrs) do
    slot
    |> cast(attrs, [:container_item_id, :location, :slot_index, :equipment_slot])
    |> validate_required([:location])
    |> validate_inclusion(:location, @locations)
    |> validate_inclusion(:equipment_slot, @equipment_slots)
    |> validate_number(:slot_index, greater_than_or_equal_to: 0)
    |> validate_shape()
    |> foreign_key_constraint(:character_id)
    |> foreign_key_constraint(:item_instance_id)
    |> foreign_key_constraint(:container_item_id)
    |> unique_constraint(:item_instance_id)
    |> check_constraint(:location, name: :inventory_slots_valid_location)
    |> check_constraint(:location, name: :inventory_slots_shape)
  end

  defp validate_shape(changeset) do
    location = get_field(changeset, :location)
    slot_index = get_field(changeset, :slot_index)
    equipment_slot = get_field(changeset, :equipment_slot)
    container_item_id = get_field(changeset, :container_item_id)

    valid? =
      case location do
        "equipment" ->
          not is_nil(equipment_slot) and is_nil(slot_index) and is_nil(container_item_id)

        "bag" ->
          is_nil(equipment_slot) and slot_index in 0..3 and is_nil(container_item_id)

        "inventory" ->
          is_nil(equipment_slot) and is_integer(slot_index) and is_nil(container_item_id)

        "bag_content" ->
          is_nil(equipment_slot) and is_integer(slot_index) and not is_nil(container_item_id)

        _other ->
          true
      end

    if valid?,
      do: changeset,
      else: add_error(changeset, :location, "does not match its slot fields")
  end
end
