defmodule Grimmorts.Groups.PartyMember do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Groups.Party

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "party_members" do
    belongs_to :party, Party
    belongs_to :character, Character
    field :role, :string, default: "member"
    field :joined_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(member, attrs) do
    member
    |> cast(attrs, [:role, :joined_at])
    |> validate_required([:party_id, :character_id, :role, :joined_at])
    |> validate_inclusion(:role, ~w(leader member))
    |> foreign_key_constraint(:party_id)
    |> foreign_key_constraint(:character_id)
    |> unique_constraint(:character_id)
    |> check_constraint(:role, name: :party_members_valid_role)
  end
end
