defmodule Grimmorts.Chat.ModerationRecord do
  @moduledoc """
  Immutable authenticated chat evidence retained for moderation review.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Grimmorts.Characters.Character
  alias Grimmorts.Groups.Party

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  @type t :: %__MODULE__{}

  schema "chat_moderation_records" do
    belongs_to :sender_character, Character
    belongs_to :recipient_character, Character
    belongs_to :party, Party

    field :sender_name, :string
    field :recipient_name, :string
    field :channel, :string
    field :body, :string
    field :metadata, :map, default: %{}

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(record, attrs) do
    record
    |> cast(attrs, [
      :sender_character_id,
      :recipient_character_id,
      :party_id,
      :sender_name,
      :recipient_name,
      :channel,
      :body,
      :metadata
    ])
    |> validate_required([:sender_character_id, :sender_name, :channel, :body])
    |> validate_inclusion(:channel, ~w(say group tell))
    |> validate_length(:sender_name, min: 1, max: 64)
    |> validate_length(:recipient_name, max: 64)
    |> validate_length(:body, min: 1, max: 280)
    |> foreign_key_constraint(:sender_character_id)
    |> foreign_key_constraint(:recipient_character_id)
    |> foreign_key_constraint(:party_id)
    |> check_constraint(:channel,
      name: :chat_moderation_records_valid_channel
    )
  end
end
