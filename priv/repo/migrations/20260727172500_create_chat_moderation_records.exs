defmodule Grimmorts.Repo.Migrations.CreateChatModerationRecords do
  use Ecto.Migration

  def change do
    create table(:chat_moderation_records, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :sender_character_id,
          references(:characters, type: :binary_id, on_delete: :nilify_all)

      add :recipient_character_id,
          references(:characters, type: :binary_id, on_delete: :nilify_all)

      add :party_id,
          references(:parties, type: :binary_id, on_delete: :nilify_all)

      add :sender_name, :string, null: false
      add :recipient_name, :string
      add :channel, :string, null: false
      add :body, :text, null: false
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:chat_moderation_records, [:sender_character_id, :inserted_at])
    create index(:chat_moderation_records, [:recipient_character_id, :inserted_at])
    create index(:chat_moderation_records, [:party_id, :inserted_at])

    create constraint(:chat_moderation_records, :chat_moderation_records_valid_channel,
             check: "channel IN ('say', 'group', 'tell')"
           )
  end
end
