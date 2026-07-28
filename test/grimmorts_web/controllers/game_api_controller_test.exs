defmodule GrimmortsWeb.GameApiControllerTest do
  use GrimmortsWeb.ConnCase, async: false

  import Ecto.Query
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters
  alias Grimmorts.GameSession
  alias Grimmorts.Groups
  alias Grimmorts.Groups.HirelingContract
  alias Grimmorts.Inventory
  alias Grimmorts.Inventory.{InventorySlot, ItemInstance}
  alias Grimmorts.Loot
  alias Grimmorts.Loot.{LootAllocation, PublicDrop}
  alias Grimmorts.Quests
  alias Grimmorts.Repo
  alias Grimmorts.World
  alias Grimmorts.World.ZoneServer

  setup :register_and_log_in_user

  setup %{conn: conn, scope: scope} do
    character = character_fixture(scope)
    assert {:ok, _selected} = Characters.select_character(scope, character.id)

    conn = put_req_header(conn, "accept", "application/json")
    %{conn: conn, character: character}
  end

  test "bootstrap returns the selected character's durable gameplay state", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    assert {:ok, %{party: party}} = Groups.create_party(scope, character.id)

    assert {:ok, hireling} =
             Groups.hire(scope, party.id, character.id, %{
               npc_key: "road_warden",
               role_key: "tank",
               periodic_fee: 12
             })

    assert {:ok, equipment} =
             Inventory.create_item(scope, character.id, %{
               template_key: "guarded_blade",
               quantity: 1
             })

    assert {:ok, _slot} =
             Inventory.place_item(scope, character.id, equipment.id, %{
               location: "equipment",
               equipment_slot: "primary"
             })

    assert {:ok, _progress} =
             Quests.put_progress(scope, character.id, %{
               quest_key: "beyond_the_lanterns",
               status: "active",
               objectives: %{"kills" => 1}
             })

    assert {:ok, allocation} =
             Loot.offer(scope, character.id, %{
               source_key: "ash_gnawer:bootstrap",
               template_key: "mossbound_staff",
               zone_key: "gloamreach",
               zone_instance_key: "gloamreach-1",
               position_x: 100,
               position_y: 0,
               position_z: 200
             })

    page_socket_token = GameSession.sign(scope.user.id, character.id)

    response =
      conn
      |> get(~p"/api/game/bootstrap")
      |> json_response(200)

    assert response["api_version"] == 1
    assert response["character"]["id"] == character.id
    assert response["character"]["class_key"] == character.class_key
    assert response["character"]["unlocked_anchors"] == ["lanternwatch"]
    assert response["session"]["socket_path"] == "/game_socket"
    assert response["session"]["protocol_version"] == GameSession.protocol_version()
    refute Map.has_key?(response["session"], "socket_token")
    assert {:ok, claims} = GameSession.verify(page_socket_token)
    assert claims["character_id"] == character.id

    assert response["party"]["id"] == party.id
    assert response["party"]["capacity"] == 6
    assert hd(response["party"]["members"])["character"]["id"] == character.id
    assert hd(response["party"]["hirelings"])["id"] == hireling.id

    assert response["inventory"]["equipment_slot_count"] == 16
    assert response["inventory"]["bag_slot_count"] == 4

    primary =
      Enum.find(response["inventory"]["equipment"], &(&1["slot"] == "primary"))

    assert primary["item"]["id"] == equipment.id

    assert Enum.find(
             response["quests"],
             &(&1["quest_key"] == "beyond_the_lanterns")
           )

    assert hd(response["pending_loot"])["id"] == allocation.id
    assert hd(response["pending_loot"])["actions"]["take"]["body"]["decision"] == "taken"
  end

  test "bootstrap requires a selected character", %{conn: conn, scope: scope} do
    assert {:ok, _selected} =
             Characters.select_character(
               scope,
               character_fixture(scope).id
             )

    user_id = scope.user.id

    from(character in Grimmorts.Characters.Character,
      where: character.user_id == ^user_id
    )
    |> Grimmorts.Repo.update_all(set: [selected_at: nil])

    response =
      conn
      |> get(~p"/api/game/bootstrap")
      |> json_response(409)

    assert response["error"]["code"] == "character_required"
  end

  test "loot decisions are scoped to the selected character", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    assert {:ok, allocation} =
             Loot.offer(scope, character.id, %{
               source_key: "thorn_scout:decision",
               template_key: "rune_woven_cloak"
             })

    response =
      conn
      |> post(~p"/api/game/loot/#{allocation.id}/decision", %{decision: "taken"})
      |> json_response(200)

    assert response["status"] == "taken"
    assert Repo.get!(LootAllocation, allocation.id).status == "taken"
    assert Repo.get_by!(InventorySlot, item_instance_id: allocation.item_instance_id)
  end

  test "recruiter API owns contract pricing and exposes recruit and dismiss actions", %{
    conn: conn,
    character: character
  } do
    catalog =
      conn
      |> get(~p"/api/game/recruiter")
      |> json_response(200)

    healer = Enum.find(catalog["offerings"], &(&1["id"] == "dawn_mender"))

    filled_tank =
      Enum.find(catalog["unavailable_offerings"], &(&1["id"] == "ironbound_sentinel"))

    assert catalog["qualified"]
    assert healer["periodic_fee"] == 42
    assert healer["available"]
    assert healer["unavailable_reason"] == nil
    assert healer["action"]["body"] == %{"catalog_id" => "dawn_mender"}
    refute Enum.any?(catalog["offerings"], &(&1["role_key"] == "tank"))
    refute filled_tank["available"]
    assert filled_tank["unavailable_reason"] == "role_filled"
    refute Map.has_key?(filled_tank, "action")

    recruited =
      conn
      |> post(~p"/api/game/hirelings", %{
        catalog_id: "dawn_mender",
        periodic_fee: 0,
        role_key: "tank"
      })
      |> json_response(201)

    assert recruited["hireling"]["periodic_fee"] == 42
    assert recruited["hireling"]["role_key"] == "healer"
    assert recruited["hireling"]["entity_id"] == nil

    contract = Repo.get!(HirelingContract, recruited["hireling"]["id"])
    assert contract.periodic_fee == 42
    assert contract.npc_key == "dawn_mender"

    bootstrap =
      conn
      |> get(~p"/api/game/bootstrap")
      |> json_response(200)

    [serialized_contract] = bootstrap["party"]["hirelings"]

    filled_healer =
      Enum.find(
        bootstrap["recruiter"]["unavailable_offerings"],
        &(&1["id"] == "dawn_mender")
      )

    assert serialized_contract["actions"]["dismiss"]["path"] ==
             "/api/game/hirelings/#{contract.id}"

    refute Enum.any?(
             bootstrap["recruiter"]["offerings"],
             &(&1["id"] == "dawn_mender")
           )

    assert filled_healer["unavailable_reason"] == "role_filled"

    duplicate =
      conn
      |> post(~p"/api/game/hirelings", %{catalog_id: "dawn_mender"})
      |> json_response(409)

    assert duplicate["error"]["code"] == "role_filled"

    dismissed =
      conn
      |> delete(~p"/api/game/hirelings/#{contract.id}")
      |> json_response(200)

    assert dismissed["status"] == "dismissed"
    assert Repo.get!(HirelingContract, contract.id).status == "dismissed"
    assert bootstrap["character"]["id"] == character.id
  end

  test "bag drop uses the fresh character's authoritative spawn position", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    persisted_character = Repo.reload(character)
    assert persisted_character.position_x == 0
    assert persisted_character.position_y == 0
    assert persisted_character.position_z == 0
    assert World.get_assignment(scope, character.id) == nil

    {instance_id, _join} = join_character!(scope, character)

    dropped_bag = create_equipped_bag!(scope, character.id, 1)

    drop_response =
      conn
      |> post(~p"/api/game/bags/#{dropped_bag.id}/drop", %{
        position_x: 999_999,
        position_z: 999_999
      })
      |> json_response(201)

    assert drop_response["drop"]["position"] == %{
             "x" => 0,
             "y" => 0,
             "z" => 29_200
           }

    assert drop_response["drop"]["zone_instance_key"] == instance_id

    persisted_drop = Repo.get!(PublicDrop, drop_response["drop"]["id"])
    assert persisted_drop.item_instance_id == dropped_bag.id
    assert persisted_drop.zone_instance_key == instance_id
    assert persisted_drop.position_x == 0
    assert persisted_drop.position_y == 0
    assert persisted_drop.position_z == 29_200
  end

  test "bag drop follows the character's current authoritative movement", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    {instance_id, join} = join_character!(scope, character)
    destination = %{x: 6, z: 29_200}

    assert :ok =
             World.command(instance_id, join.network_id, %{
               "type" => "move_to",
               "client_seq" => 1,
               "server_tick" => join.snapshot.server_tick,
               "payload" => %{
                 "x" => destination.x,
                 "z" => destination.z
               }
             })

    assert %{position: ^destination} =
             await_character_position!(instance_id, character.id, destination)

    persisted_character = Repo.reload(character)
    assert persisted_character.position_x == 0
    assert persisted_character.position_y == 0
    assert persisted_character.position_z == 0

    dropped_bag = create_equipped_bag!(scope, character.id, 1)

    drop_response =
      conn
      |> post(~p"/api/game/bags/#{dropped_bag.id}/drop", %{
        position_x: 999_999,
        position_z: 999_999
      })
      |> json_response(201)

    assert drop_response["drop"]["zone_instance_key"] == instance_id
    assert drop_response["drop"]["position"] == %{"x" => 6, "y" => 0, "z" => 29_200}

    persisted_drop = Repo.get!(PublicDrop, drop_response["drop"]["id"])
    assert persisted_drop.position_x == 6
    assert persisted_drop.position_y == 0
    assert persisted_drop.position_z == 29_200
  end

  test "bag destroy requires confirmation", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    destroy_bag = create_equipped_bag!(scope, character.id, 1)

    confirmation_response =
      conn
      |> delete(~p"/api/game/bags/#{destroy_bag.id}", %{})
      |> json_response(422)

    confirmation = confirmation_response["error"]["details"]["confirmation"]
    assert confirmation == Inventory.destroy_confirmation(destroy_bag.id)

    destroyed_response =
      conn
      |> delete(~p"/api/game/bags/#{destroy_bag.id}", %{confirmation: confirmation})
      |> json_response(200)

    assert destroyed_response == %{"item_id" => destroy_bag.id, "status" => "destroyed"}
    refute Repo.get(ItemInstance, destroy_bag.id)
  end

  test "item move endpoint equips an owned item using a server-validated destination", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    [starter_bag] = Inventory.list_items(scope, character.id)

    assert {:ok, blade} =
             Inventory.create_item(scope, character.id, %{
               template_key: "guarded_blade",
               quantity: 1
             })

    assert {:ok, _slot} =
             Inventory.place_item(scope, character.id, blade.id, %{
               location: "bag_content",
               container_item_id: starter_bag.id,
               slot_index: 0
             })

    response =
      conn
      |> post(~p"/api/game/items/#{blade.id}/move", %{
        destination: %{
          location: "equipment",
          equipment_slot: "primary"
        }
      })
      |> json_response(200)

    assert response["status"] == "moved"
    assert response["destination"]["equipment_slot"] == "primary"

    bootstrap =
      conn
      |> get(~p"/api/game/bootstrap")
      |> json_response(200)

    primary =
      Enum.find(bootstrap["inventory"]["equipment"], &(&1["slot"] == "primary"))

    assert primary["item"]["id"] == blade.id
    assert primary["item"]["actions"]["move"]["method"] == "POST"
    assert bootstrap["inventory"]["move_contract"]["body"]["destination"]
  end

  test "bootstrap lists current-instance public loot and claim uses authoritative LOS", %{
    conn: conn,
    scope: scope,
    character: character
  } do
    instance_id = "public-loot-api-#{System.unique_integer([:positive, :monotonic])}"
    start_supervised!({ZoneServer, instance_id: instance_id})

    assert {:ok, _join} =
             ZoneServer.join(
               instance_id,
               %{
                 durable_id: character.id,
                 name: character.name,
                 class_id: character.class_key,
                 level: character.level
               },
               self()
             )

    assert {:ok, _assignment} =
             World.put_assignment(scope, character.id, %{
               zone_key: "gloamreach",
               zone_instance_key: instance_id,
               fencing_generation: 1,
               status: "active",
               checkpoint: %{}
             })

    assert {:ok, allocation} =
             Loot.offer(scope, character.id, %{
               source_key: "public-api-drop",
               template_key: "rune_woven_cloak",
               zone_key: "gloamreach",
               zone_instance_key: instance_id,
               position_x: 0,
               position_y: 0,
               position_z: 29_200
             })

    assert {:ok, _released} =
             Loot.decide(scope, character.id, allocation.id, "released")

    drop = Repo.get_by!(PublicDrop, item_instance_id: allocation.item_instance_id)

    bootstrap =
      conn
      |> get(~p"/api/game/bootstrap")
      |> json_response(200)

    [serialized_drop] = bootstrap["public_loot"]
    assert serialized_drop["id"] == drop.id
    assert serialized_drop["actions"]["claim"]["method"] == "POST"

    claimed =
      conn
      |> post(~p"/api/game/public-loot/#{drop.id}/claim", %{})
      |> json_response(200)

    assert claimed["status"] == "claimed"
    assert claimed["drop"]["id"] == drop.id
    assert Repo.get!(PublicDrop, drop.id).claimed_by_character_id == character.id
  end

  test "game API redirects an unauthenticated browser session", %{conn: _conn} do
    conn =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> get(~p"/api/game/bootstrap")

    assert redirected_to(conn) == ~p"/users/log-in"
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

  defp join_character!(scope, character) do
    instance_id = "bag-drop-api-#{System.unique_integer([:positive, :monotonic])}"
    start_supervised!({ZoneServer, instance_id: instance_id})

    assert {:ok, _assignment} =
             World.put_assignment(scope, character.id, %{
               zone_key: "gloamreach",
               zone_instance_key: instance_id,
               fencing_generation: 1,
               status: "active",
               checkpoint: %{}
             })

    assert {:ok, join} =
             World.join(
               instance_id,
               %{
                 durable_id: character.id,
                 name: character.name,
                 class_id: character.class_key,
                 level: character.level
               },
               self()
             )

    {instance_id, join}
  end

  defp await_character_position!(instance_id, character_id, expected, attempts \\ 100)

  defp await_character_position!(_instance_id, _character_id, expected, 0) do
    flunk("character did not reach #{inspect(expected)}")
  end

  defp await_character_position!(instance_id, character_id, expected, attempts) do
    case ZoneServer.character_entity(instance_id, character_id) do
      {:ok, %{position: ^expected} = entity} ->
        entity

      _other ->
        Process.sleep(10)
        await_character_position!(instance_id, character_id, expected, attempts - 1)
    end
  end
end
