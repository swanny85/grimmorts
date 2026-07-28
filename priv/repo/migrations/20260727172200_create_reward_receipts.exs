defmodule Grimmorts.Repo.Migrations.CreateRewardReceipts do
  use Ecto.Migration

  def change do
    create table(:reward_receipts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kill_id, :string, null: false
      add :zone_instance_key, :string, null: false
      add :server_tick, :bigint, null: false
      add :npc_key, :string, null: false
      add :recipient_ids, {:array, :binary_id}, null: false, default: []
      add :event_payload, :map, null: false, default: %{}
      add :processed_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:reward_receipts, [:kill_id])
    create index(:reward_receipts, [:zone_instance_key, :server_tick])
  end
end
