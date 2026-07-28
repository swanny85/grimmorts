defmodule Grimmorts.InventoryTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Inventory
  alias Grimmorts.Inventory.{InventorySlot, ItemInstance}
  alias Grimmorts.Loot

  test "exposes sixteen equipment slots, four bag slots, and rejects nested bags" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    [starter_bag] = Inventory.list_items(scope, character.id)

    assert length(Inventory.equipment_slots()) == 16
    assert Inventory.bag_slot_count() == 4

    assert {:ok, second_bag} =
             Inventory.create_item(scope, character.id, %{
               template_key: "field_pack",
               quantity: 1,
               container_capacity: 8
             })

    assert {:error, :nested_bags_not_allowed} =
             Inventory.place_item(scope, character.id, second_bag.id, %{
               location: "bag_content",
               container_item_id: starter_bag.id,
               slot_index: 0
             })

    assert {:ok, slot} =
             Inventory.place_item(scope, character.id, second_bag.id, %{
               location: "bag",
               slot_index: 1
             })

    assert slot.location == "bag"
  end

  test "destroying a bag requires its exact confirmation and deletes all contents atomically" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    bag = create_equipped_bag!(scope, character.id, 1)

    assert {:ok, item} =
             Inventory.create_item(scope, character.id, %{
               template_key: "rusted_token",
               quantity: 1
             })

    assert {:ok, _slot} =
             Inventory.place_item(scope, character.id, item.id, %{
               location: "bag_content",
               container_item_id: bag.id,
               slot_index: 0
             })

    assert {:error, {:confirmation_required, confirmation}} =
             Inventory.destroy_bag(scope, character.id, bag.id)

    assert Repo.get(ItemInstance, bag.id)
    assert Repo.get(ItemInstance, item.id)

    assert {:ok, deleted_bag} =
             Inventory.destroy_bag(scope, character.id, bag.id, confirmation)

    assert deleted_bag.id == bag.id
    refute Repo.get(ItemInstance, bag.id)
    refute Repo.get(ItemInstance, item.id)
  end

  test "moves content-defined equipment between a bag and its compatible body slot" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    [starter_bag] = Inventory.list_items(scope, character.id)

    assert {:ok, blade} =
             Inventory.create_item(scope, character.id, %{
               template_key: "guarded_blade",
               quantity: 1
             })

    assert {:ok, _stored} =
             Inventory.place_item(scope, character.id, blade.id, %{
               location: "bag_content",
               container_item_id: starter_bag.id,
               slot_index: 0
             })

    assert {:error, :wrong_equipment_slot} =
             Inventory.move_item(scope, character.id, blade.id, %{
               location: "equipment",
               equipment_slot: "secondary"
             })

    assert {:ok, equipped} =
             Inventory.move_item(scope, character.id, blade.id, %{
               location: "equipment",
               equipment_slot: "primary"
             })

    assert equipped.location == "equipment"
    assert equipped.equipment_slot == "primary"

    assert {:ok, returned} =
             Inventory.move_item(scope, character.id, blade.id, %{
               location: "bag_content",
               container_item_id: starter_bag.id,
               slot_index: 0
             })

    assert returned.location == "bag_content"
    assert returned.container_item_id == starter_bag.id
  end

  test "a dropped bag stays owner-only for 30 seconds then public for five full minutes" do
    source_scope = user_scope_fixture()
    claimant_scope = user_scope_fixture()
    source = character_fixture(source_scope)
    claimant = character_fixture(claimant_scope)
    bag = create_equipped_bag!(source_scope, source.id, 1)

    assert {:ok, content} =
             Inventory.create_item(source_scope, source.id, %{
               template_key: "camp_relic",
               quantity: 1
             })

    assert {:ok, _slot} =
             Inventory.place_item(source_scope, source.id, content.id, %{
               location: "bag_content",
               container_item_id: bag.id,
               slot_index: 0
             })

    assert {:ok, drop} =
             Inventory.drop_bag(source_scope, source.id, bag.id, ground_location())

    assert DateTime.diff(drop.owner_until, drop.inserted_at, :second) in 29..30
    assert DateTime.diff(drop.expires_at, drop.owner_until, :second) == 300
    refute Enum.any?(Inventory.list_items(source_scope, source.id), &(&1.id == content.id))

    qualification = claim_qualification()

    assert {:error, :owner_locked} =
             Loot.claim_public_drop(claimant_scope, claimant.id, drop.id, qualification)

    drop
    |> Ecto.Changeset.change(
      owner_until: DateTime.add(DateTime.utc_now(:microsecond), -1, :second)
    )
    |> Repo.update!()

    assert {:ok, claimed} =
             Loot.claim_public_drop(claimant_scope, claimant.id, drop.id, qualification)

    assert claimed.claimed_by_character_id == claimant.id
    assert Repo.get!(ItemInstance, bag.id).character_id == claimant.id
    assert Repo.get!(ItemInstance, content.id).character_id == claimant.id

    assert Repo.get_by!(InventorySlot, item_instance_id: content.id).character_id ==
             claimant.id
  end

  defp create_equipped_bag!(scope, character_id, slot_index) do
    assert {:ok, bag} =
             Inventory.create_item(scope, character_id, %{
               template_key: "field_pack",
               quantity: 1,
               container_capacity: 8
             })

    assert {:ok, _slot} =
             Inventory.place_item(scope, character_id, bag.id, %{
               location: "bag",
               slot_index: slot_index
             })

    bag
  end

  defp ground_location do
    %{
      zone_key: "gloamreach",
      zone_instance_key: "gloamreach-1",
      position_x: 1_000,
      position_y: 0,
      position_z: 2_000
    }
  end

  defp claim_qualification do
    %{
      zone_instance_key: "gloamreach-1",
      position_x: 1_000,
      position_y: 0,
      position_z: 2_000,
      line_of_sight?: true
    }
  end
end
