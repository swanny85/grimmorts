defmodule Grimmorts.Repo.Migrations.HardenGameEconomy do
  use Ecto.Migration

  def change do
    alter table(:loot_allocations) do
      add :zone_key, :string, null: false, default: "gloamreach"
      add :zone_instance_key, :string, null: false, default: "gloamreach-1"
      add :position_x, :integer, null: false, default: 0
      add :position_y, :integer, null: false, default: 0
      add :position_z, :integer, null: false, default: 0
    end

    create index(:loot_allocations, [:status, :releases_at])
    create index(:hireling_contracts, [:status, :next_charge_at])
  end
end
