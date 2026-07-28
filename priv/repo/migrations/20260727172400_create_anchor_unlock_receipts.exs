defmodule Grimmorts.Repo.Migrations.CreateAnchorUnlockReceipts do
  use Ecto.Migration

  def change do
    create table(:anchor_unlock_receipts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :event_key, :string, null: false

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :anchor_id, :string, null: false
      add :zone_instance_key, :string, null: false
      add :server_tick, :bigint, null: false
      add :processed_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:anchor_unlock_receipts, [:event_key])
    create index(:anchor_unlock_receipts, [:character_id, :inserted_at])
  end
end
