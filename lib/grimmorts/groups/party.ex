defmodule Grimmorts.Groups.Party do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Groups.{HirelingContract, PartyInvite, PartyMember}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "parties" do
    belongs_to :leader_character, Character
    field :status, :string, default: "active"

    has_many :members, PartyMember
    has_many :invites, PartyInvite
    has_many :hireling_contracts, HirelingContract

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(party, attrs \\ %{}) do
    party
    |> cast(attrs, [:status])
    |> validate_required([:leader_character_id, :status])
    |> validate_inclusion(:status, ~w(active disbanded))
    |> foreign_key_constraint(:leader_character_id)
    |> check_constraint(:status, name: :parties_valid_status)
  end
end
