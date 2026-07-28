defmodule Grimmorts.ContentTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Content
  alias Grimmorts.Content.Con

  test "loads the seven class archetypes and versioned starter zone" do
    assert Content.version() == "v1"
    assert length(Content.list("classes")) == 7
    assert {:ok, %{"name" => "Enchanter"}} = Content.get("classes", "enchanter")
    assert {:ok, %{"id" => "gloamreach"}} = Content.get("zone", "gloamreach")
    assert length(Content.list("camps")) == 5
    assert length(Content.list("loot_tables")) == 4
  end

  test "finds class abilities by stable identifier" do
    assert {:ok, ability} = Content.ability("wizard", "ley_step")
    assert ability["effect"] == "group_port"
    assert ability["targeting"] == "self"
    assert ability["resource_cost"] == 70
    assert :error = Content.ability("wizard", "not_real")
  end

  test "camp spawns and loot entries reference versioned NPCs and items" do
    npc_ids = Content.list("npcs") |> MapSet.new(& &1["id"])
    item_ids = Content.list("items") |> MapSet.new(& &1["id"])

    for camp <- Content.list("camps"), spawn <- camp["spawns"] do
      assert MapSet.member?(npc_ids, spawn["npc_id"])
      assert spawn["patrol"] != []
    end

    for table <- Content.list("loot_tables"), entry <- table["entries"], entry["item_id"] do
      assert MapSet.member?(item_ids, entry["item_id"])
    end
  end

  test "loads the Road Warden and broad Moss Bridge discovery area" do
    assert {:ok, warden} = Content.get("npcs", "road_warden")
    refute warden["aggressive"]
    assert warden["interaction_id"] == "road_warden"

    zone = Content.fetch!("zone", "gloamreach")
    assert [%{"id" => "moss_bridge", "objective" => "discover"}] = zone["discoverable_areas"]

    assert %{
             "id" => "ashen_hollow",
             "entity_id" => 1_009,
             "unlockable" => true,
             "interaction_id" => "port_anchor"
           } = Enum.find(zone["port_anchors"], &(&1["id"] == "ashen_hollow"))
  end

  test "loads town service NPCs and the personal-loot tutorial objective" do
    assert {:ok, %{"interaction_id" => "vendor", "aggressive" => false}} =
             Content.get("npcs", "briarwatch_provisioner")

    assert {:ok, %{"interaction_id" => "hireling_recruiter", "aggressive" => false}} =
             Content.get("npcs", "briarwatch_recruiter")

    assert {:ok, tutorial} = Content.get("quests", "beyond_the_lanterns")
    assert tutorial["objective"] == "loot"
    assert tutorial["target"] == "personal_loot"
    assert tutorial["count"] == 1
  end

  test "maps relative difficulty and ultra rares to minimap colors" do
    assert Con.color(5, 1, false) == "green"
    assert Con.color(5, 3, false) == "light_blue"
    assert Con.color(5, 4, false) == "blue"
    assert Con.color(5, 5, false) == "yellow"
    assert Con.color(5, 7, false) == "red"
    assert Con.color(5, 8, false) == "purple"
    assert Con.color(5, 1, true) == "orange"
  end
end
