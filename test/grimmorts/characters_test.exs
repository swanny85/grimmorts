defmodule Grimmorts.CharactersTest do
  use Grimmorts.DataCase, async: true

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters
  alias Grimmorts.Inventory

  describe "character roster" do
    test "creates a level-one character in the first slot with a starter bag" do
      scope = user_scope_fixture()

      assert {:ok, character} =
               Characters.create_character(scope, %{
                 name: "Aldren",
                 class_key: "vanguard"
               })

      assert character.slot == 1
      assert character.level == 1
      assert character.experience == 0
      assert character.experience_debt == 0
      assert character.coin == 0
      assert character.zone_key == "gloamreach"
      assert character.unlocked_anchors == ["lanternwatch"]

      assert [bag] = Inventory.list_items(scope, character.id)
      assert bag.template_key == "starter_satchel"
      assert bag.container_capacity == 8

      assert [slot] = Inventory.list_slots(scope, character.id)
      assert slot.location == "bag"
      assert slot.slot_index == 0
      assert slot.item_instance_id == bag.id
    end

    test "persists unique unlocked port anchors across checkpoints" do
      scope = user_scope_fixture()
      character = character_fixture(scope)

      assert {:ok, updated} =
               Characters.unlock_anchor(scope, character.id, "ashen_hollow")

      assert updated.unlocked_anchors == ["ashen_hollow", "lanternwatch"]

      assert {:ok, replayed} =
               Characters.unlock_anchor(scope, character.id, "ashen_hollow")

      assert replayed.unlocked_anchors == updated.unlocked_anchors

      assert {:ok, checkpointed} =
               Characters.checkpoint_character(character.id, %{
                 zone_key: "gloamreach",
                 position_x: 3_200,
                 position_y: 0,
                 position_z: 8_400,
                 experience: 75,
                 experience_debt: 10,
                 unlocked_anchors: replayed.unlocked_anchors
               })

      assert checkpointed.position_x == 3_200
      assert checkpointed.experience == 75
      assert checkpointed.unlocked_anchors == ["ashen_hollow", "lanternwatch"]
    end

    test "allows exactly eight characters per account" do
      scope = user_scope_fixture()

      characters =
        for _slot <- 1..8 do
          character_fixture(scope)
        end

      assert Enum.map(characters, & &1.slot) == Enum.to_list(1..8)

      assert {:error, changeset} =
               Characters.create_character(scope, %{
                 name: unique_character_name(),
                 class_key: "cleric"
               })

      assert "all 8 character slots are occupied" in errors_on(changeset).slot
      assert length(Characters.list_characters(scope)) == 8
    end

    test "enforces globally unique normalized character names" do
      first_scope = user_scope_fixture()
      second_scope = user_scope_fixture()
      character_fixture(first_scope, %{name: "Nightbriar"})

      assert {:error, changeset} =
               Characters.create_character(second_scope, %{
                 name: "  NIGHTBRIAR  ",
                 class_key: "druid"
               })

      assert "has already been taken" in errors_on(changeset).name
    end

    test "only accepts one of the seven initial classes" do
      scope = user_scope_fixture()

      assert {:error, changeset} =
               Characters.create_character(scope, %{
                 name: "Wanderer",
                 class_key: "necromancer"
               })

      assert "is invalid" in errors_on(changeset).class_key
    end
  end
end
