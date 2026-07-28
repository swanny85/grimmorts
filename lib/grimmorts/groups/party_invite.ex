defmodule Grimmorts.Groups.PartyInvite do
  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Groups.Party

  @statuses ~w(pending accepted declined expired cancelled)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "party_invites" do
    belongs_to :party, Party
    belongs_to :inviter_character, Character
    belongs_to :invited_character, Character

    field :status, :string, default: "pending"
    field :expires_at, :utc_datetime_usec
    field :responded_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(invite, attrs) do
    invite
    |> cast(attrs, [:status, :expires_at, :responded_at])
    |> validate_required([
      :party_id,
      :inviter_character_id,
      :invited_character_id,
      :status,
      :expires_at
    ])
    |> validate_inclusion(:status, @statuses)
    |> foreign_key_constraint(:party_id)
    |> foreign_key_constraint(:inviter_character_id)
    |> foreign_key_constraint(:invited_character_id)
    |> unique_constraint([:party_id, :invited_character_id])
    |> check_constraint(:status, name: :party_invites_valid_status)
  end
end
