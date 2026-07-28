defmodule Grimmorts.Repo.Migrations.CreateZoneInstanceLeases do
  use Ecto.Migration

  def change do
    create table(:zone_instance_leases, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :instance_id, :string, null: false
      add :owner_node, :string, null: false
      add :generation, :bigint, null: false
      add :lease_expires_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:zone_instance_leases, [:instance_id])
    create index(:zone_instance_leases, [:lease_expires_at])

    create constraint(:zone_instance_leases, :zone_instance_leases_generation_positive,
             check: "generation > 0"
           )
  end
end
