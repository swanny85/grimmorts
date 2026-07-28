defmodule Grimmorts.Repo.Migrations.CreateGameDomain do
  use Ecto.Migration

  def change do
    create table(:characters, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :slot, :smallint, null: false
      add :name, :string, null: false
      add :normalized_name, :string, null: false
      add :class_key, :string, null: false
      add :level, :smallint, null: false, default: 1
      add :experience, :bigint, null: false, default: 0
      add :experience_debt, :bigint, null: false, default: 0
      add :coin, :bigint, null: false, default: 0
      add :zone_key, :string, null: false, default: "gloamreach"
      add :position_x, :integer, null: false, default: 0
      add :position_y, :integer, null: false, default: 0
      add :position_z, :integer, null: false, default: 0
      add :bind_zone_key, :string, null: false, default: "gloamreach"
      add :selected_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:characters, [:user_id, :slot])
    create unique_index(:characters, [:normalized_name])
    create index(:characters, [:user_id])

    create constraint(:characters, :characters_slot_range, check: "slot BETWEEN 1 AND 8")
    create constraint(:characters, :characters_level_positive, check: "level >= 1")

    create constraint(:characters, :characters_progress_non_negative,
             check: "experience >= 0 AND experience_debt >= 0 AND coin >= 0"
           )

    create constraint(:characters, :characters_valid_class,
             check:
               "class_key IN ('vanguard', 'cleric', 'rogue', 'ranger', 'wizard', 'druid', 'enchanter')"
           )

    create table(:quest_progress, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :quest_key, :string, null: false
      add :status, :string, null: false, default: "active"
      add :objectives, :map, null: false, default: %{}
      add :completed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:quest_progress, [:character_id, :quest_key])

    create constraint(:quest_progress, :quest_progress_valid_status,
             check: "status IN ('active', 'completed', 'abandoned')"
           )

    create table(:item_instances, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :template_key, :string, null: false
      add :quantity, :integer, null: false, default: 1
      add :durability, :integer
      add :container_capacity, :smallint
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime_usec)
    end

    create index(:item_instances, [:character_id])
    create constraint(:item_instances, :item_instances_quantity_positive, check: "quantity > 0")

    create constraint(:item_instances, :item_instances_container_capacity,
             check: "container_capacity IS NULL OR container_capacity > 0"
           )

    create table(:inventory_slots, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :item_instance_id,
          references(:item_instances, type: :binary_id, on_delete: :delete_all),
          null: false

      add :container_item_id,
          references(:item_instances, type: :binary_id, on_delete: :delete_all)

      add :location, :string, null: false
      add :slot_index, :smallint
      add :equipment_slot, :string

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:inventory_slots, [:item_instance_id])

    create unique_index(:inventory_slots, [:character_id, :location, :slot_index],
             where: "location IN ('bag', 'inventory')"
           )

    create unique_index(:inventory_slots, [:character_id, :equipment_slot],
             where: "location = 'equipment'"
           )

    create unique_index(:inventory_slots, [:container_item_id, :slot_index],
             where: "location = 'bag_content'"
           )

    create constraint(:inventory_slots, :inventory_slots_valid_location,
             check: "location IN ('equipment', 'bag', 'inventory', 'bag_content')"
           )

    create constraint(:inventory_slots, :inventory_slots_shape,
             check: """
             (location = 'equipment' AND equipment_slot IS NOT NULL AND slot_index IS NULL AND container_item_id IS NULL)
             OR (location = 'bag' AND equipment_slot IS NULL AND slot_index BETWEEN 0 AND 3 AND container_item_id IS NULL)
             OR (location = 'inventory' AND equipment_slot IS NULL AND slot_index >= 0 AND container_item_id IS NULL)
             OR (location = 'bag_content' AND equipment_slot IS NULL AND slot_index >= 0 AND container_item_id IS NOT NULL)
             """
           )

    create table(:parties, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :leader_character_id,
          references(:characters, type: :binary_id, on_delete: :delete_all),
          null: false

      add :status, :string, null: false, default: "active"

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:parties, :parties_valid_status, check: "status IN ('active', 'disbanded')")

    create table(:party_members, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :party_id, references(:parties, type: :binary_id, on_delete: :delete_all), null: false

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :role, :string, null: false, default: "member"
      add :joined_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:party_members, [:character_id])
    create unique_index(:party_members, [:party_id, :character_id])

    create constraint(:party_members, :party_members_valid_role,
             check: "role IN ('leader', 'member')"
           )

    create table(:party_invites, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :party_id, references(:parties, type: :binary_id, on_delete: :delete_all), null: false

      add :inviter_character_id,
          references(:characters, type: :binary_id, on_delete: :delete_all),
          null: false

      add :invited_character_id,
          references(:characters, type: :binary_id, on_delete: :delete_all),
          null: false

      add :status, :string, null: false, default: "pending"
      add :expires_at, :utc_datetime_usec, null: false
      add :responded_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:party_invites, [:party_id, :invited_character_id],
             where: "status = 'pending'"
           )

    create constraint(:party_invites, :party_invites_valid_status,
             check: "status IN ('pending', 'accepted', 'declined', 'expired', 'cancelled')"
           )

    create table(:hireling_contracts, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :party_id, references(:parties, type: :binary_id, on_delete: :delete_all), null: false
      add :npc_key, :string, null: false
      add :role_key, :string, null: false
      add :status, :string, null: false, default: "active"
      add :periodic_fee, :bigint, null: false
      add :next_charge_at, :utc_datetime_usec, null: false
      add :dismiss_at, :utc_datetime_usec
      add :last_billing_key, :string

      timestamps(type: :utc_datetime_usec)
    end

    create index(:hireling_contracts, [:party_id, :status])

    create constraint(:hireling_contracts, :hireling_contracts_fee_non_negative,
             check: "periodic_fee >= 0"
           )

    create constraint(:hireling_contracts, :hireling_contracts_valid_status,
             check: "status IN ('active', 'grace', 'dismissed')"
           )

    create table(:loot_allocations, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :item_instance_id,
          references(:item_instances, type: :binary_id, on_delete: :nilify_all)

      add :source_key, :string, null: false
      add :template_key, :string, null: false
      add :status, :string, null: false, default: "offered"
      add :offered_at, :utc_datetime_usec, null: false
      add :releases_at, :utc_datetime_usec, null: false
      add :decided_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:loot_allocations, [:source_key, :character_id, :template_key])
    create index(:loot_allocations, [:character_id, :status])

    create constraint(:loot_allocations, :loot_allocations_valid_status,
             check: "status IN ('offered', 'taken', 'released', 'expired')"
           )

    create table(:public_drops, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :item_instance_id,
          references(:item_instances, type: :binary_id, on_delete: :delete_all),
          null: false

      add :owner_character_id,
          references(:characters, type: :binary_id, on_delete: :nilify_all)

      add :zone_key, :string, null: false
      add :zone_instance_key, :string, null: false
      add :position_x, :integer, null: false
      add :position_y, :integer, null: false
      add :position_z, :integer, null: false
      add :status, :string, null: false, default: "available"
      add :owner_until, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec, null: false

      add :claimed_by_character_id,
          references(:characters, type: :binary_id, on_delete: :nilify_all)

      add :claimed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create index(:public_drops, [:zone_instance_key, :status, :expires_at])

    create constraint(:public_drops, :public_drops_valid_status,
             check: "status IN ('available', 'claimed', 'expired')"
           )

    create table(:currency_entries, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :idempotency_key, :string, null: false
      add :reason, :string, null: false
      add :amount, :bigint, null: false
      add :balance_after, :bigint, null: false
      add :metadata, :map, null: false, default: %{}

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:currency_entries, [:character_id, :idempotency_key])
    create constraint(:currency_entries, :currency_entries_nonzero, check: "amount <> 0")

    create constraint(:currency_entries, :currency_entries_balance_non_negative,
             check: "balance_after >= 0"
           )

    create table(:zone_assignments, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :character_id, references(:characters, type: :binary_id, on_delete: :delete_all),
        null: false

      add :zone_key, :string, null: false
      add :zone_instance_key, :string, null: false
      add :fencing_generation, :bigint, null: false, default: 1
      add :status, :string, null: false, default: "assigned"
      add :checkpoint, :map, null: false, default: %{}
      add :checkpointed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:zone_assignments, [:character_id])
    create index(:zone_assignments, [:zone_instance_key, :status])

    create constraint(:zone_assignments, :zone_assignments_generation_positive,
             check: "fencing_generation > 0"
           )

    create constraint(:zone_assignments, :zone_assignments_valid_status,
             check: "status IN ('assigned', 'active', 'transferring', 'offline')"
           )

    create table(:outbox_events, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :aggregate_type, :string, null: false
      add :aggregate_id, :binary_id, null: false
      add :event_type, :string, null: false
      add :payload, :map, null: false, default: %{}
      add :idempotency_key, :string, null: false
      add :status, :string, null: false, default: "pending"
      add :attempts, :integer, null: false, default: 0
      add :available_at, :utc_datetime_usec, null: false
      add :processed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:outbox_events, [:idempotency_key])
    create index(:outbox_events, [:status, :available_at])

    create constraint(:outbox_events, :outbox_events_attempts_non_negative,
             check: "attempts >= 0"
           )

    create constraint(:outbox_events, :outbox_events_valid_status,
             check: "status IN ('pending', 'processing', 'processed', 'failed')"
           )
  end
end
