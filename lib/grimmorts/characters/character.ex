defmodule Grimmorts.Characters.Character do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Accounts.User

  @classes ~w(vanguard cleric rogue ranger wizard druid enchanter)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "characters" do
    belongs_to :user, User, type: :id

    field :slot, :integer
    field :name, :string
    field :normalized_name, :string
    field :class_key, :string
    field :level, :integer, default: 1
    field :experience, :integer, default: 0
    field :experience_debt, :integer, default: 0
    field :coin, :integer, default: 0
    field :zone_key, :string, default: "gloamreach"
    field :position_x, :integer, default: 0
    field :position_y, :integer, default: 0
    field :position_z, :integer, default: 0
    field :bind_zone_key, :string, default: "gloamreach"
    field :unlocked_anchors, {:array, :string}, default: ["lanternwatch"]
    field :selected_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def classes, do: @classes

  def class_options do
    Enum.map(@classes, fn class_key ->
      {class_key |> String.replace("_", " ") |> String.capitalize(), class_key}
    end)
  end

  def creation_changeset(character, attrs, slot) do
    character
    |> cast(attrs, [:name, :class_key])
    |> put_change(:slot, slot)
    |> update_change(:name, &String.trim/1)
    |> put_normalized_name()
    |> validate_required([:slot, :name, :normalized_name, :class_key])
    |> validate_number(:slot, greater_than_or_equal_to: 1, less_than_or_equal_to: 8)
    |> validate_length(:name, min: 3, max: 20)
    |> validate_format(:name, ~r/^[A-Za-z][A-Za-z0-9']*$/,
      message: "must start with a letter and contain only letters, numbers, or apostrophes"
    )
    |> validate_inclusion(:class_key, @classes)
    |> unsafe_validate_unique([:normalized_name], Grimmorts.Repo, error_key: :name)
    |> unique_constraint(:name, name: :characters_normalized_name_index)
    |> unique_constraint([:user_id, :slot])
    |> check_constraint(:slot, name: :characters_slot_range)
  end

  def checkpoint_changeset(character, attrs) do
    character
    |> cast(attrs, [
      :zone_key,
      :position_x,
      :position_y,
      :position_z,
      :experience,
      :experience_debt,
      :unlocked_anchors
    ])
    |> validate_required([
      :zone_key,
      :position_x,
      :position_y,
      :position_z,
      :experience,
      :experience_debt,
      :unlocked_anchors
    ])
    |> validate_number(:experience, greater_than_or_equal_to: 0)
    |> validate_number(:experience_debt, greater_than_or_equal_to: 0)
    |> validate_length(:unlocked_anchors, min: 1, max: 64)
    |> validate_change(:unlocked_anchors, fn :unlocked_anchors, anchors ->
      if Enum.all?(anchors, &(is_binary(&1) and byte_size(&1) in 1..64)),
        do: [],
        else: [unlocked_anchors: "must contain valid anchor identifiers"]
    end)
    |> update_change(:unlocked_anchors, &(&1 |> Enum.uniq() |> Enum.sort()))
    |> check_constraint(:unlocked_anchors,
      name: :characters_unlocked_anchors_not_empty
    )
    |> check_constraint(:experience, name: :characters_progress_non_negative)
  end

  defp put_normalized_name(changeset) do
    case get_field(changeset, :name) do
      name when is_binary(name) -> put_change(changeset, :normalized_name, String.downcase(name))
      _other -> changeset
    end
  end
end
