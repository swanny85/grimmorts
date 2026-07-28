defmodule GrimmortsWeb.NativeCharacterControllerTest do
  use GrimmortsWeb.ConnCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.{Accounts, Characters, GameSession}
  alias Grimmorts.Accounts.Scope

  setup %{conn: conn} do
    user =
      user_fixture()
      |> set_password()

    scope = Scope.for_user(user)
    token = Accounts.generate_native_session_token(user)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")

    %{conn: conn, user: user, scope: scope}
  end

  test "lists and creates characters through the account-scoped roster", %{
    conn: conn,
    scope: scope
  } do
    empty =
      conn
      |> get(~p"/api/native/v1/characters")
      |> json_response(200)

    assert empty["api_version"] == 1
    assert empty["characters"] == []
    assert empty["selected_character_id"] == nil
    assert length(empty["classes"]) == 7

    created =
      conn
      |> recycle()
      |> put_req_header("accept", "application/json")
      |> put_req_header(
        "authorization",
        get_req_header(conn, "authorization") |> List.first()
      )
      |> post(~p"/api/native/v1/characters", %{
        character: %{name: "Godotward", class_key: "enchanter"}
      })
      |> json_response(201)

    assert created["character"]["name"] == "Godotward"
    assert created["character"]["class_key"] == "enchanter"
    assert created["character"]["slot"] == 1
    assert created["character"]["selected"] == false
    assert Enum.map(created["characters"], & &1["id"]) == [created["character"]["id"]]

    assert [persisted] = Characters.list_characters(scope)
    assert persisted.id == created["character"]["id"]
  end

  test "character creation returns field validation errors", %{conn: conn} do
    response =
      conn
      |> post(~p"/api/native/v1/characters", %{
        character: %{name: "!", class_key: "not_a_class"}
      })
      |> json_response(422)

    assert response["error"]["code"] == "validation_failed"
    assert response["error"]["details"]["name"]
    assert response["error"]["details"]["class_key"]
  end

  test "enter selects the owned character and returns a socket credential plus bootstrap", %{
    conn: conn,
    scope: scope,
    user: user
  } do
    character = character_fixture(scope, %{name: "Realmstep", class_key: "druid"})

    response =
      conn
      |> post(~p"/api/native/v1/characters/#{character.id}/enter", %{
        protocol_version: 1
      })
      |> json_response(200)

    game_session = response["game_session"]

    assert response["api_version"] == 1
    assert game_session["socket_path"] == "/game_socket"
    assert game_session["protocol_version"] == 1
    assert game_session["expires_in"] == 3_600
    assert is_binary(game_session["token"])
    assert response["bootstrap"]["api_version"] == 1
    assert response["bootstrap"]["character"]["id"] == character.id
    assert response["bootstrap"]["session"]["socket_path"] == "/game_socket"

    assert {:ok, claims} = GameSession.verify(game_session["token"])
    assert claims["user_id"] == user.id
    assert claims["character_id"] == character.id
    assert Characters.get_selected_character(scope).id == character.id
  end

  test "enter rejects another account's character", %{conn: conn, scope: scope} do
    own_character = character_fixture(scope, %{name: "OwnedHero"})
    other_scope = user_scope_fixture()
    other_character = character_fixture(other_scope, %{name: "OtherHero"})

    response =
      conn
      |> post(~p"/api/native/v1/characters/#{other_character.id}/enter", %{
        protocol_version: 1
      })
      |> json_response(404)

    assert response["error"]["code"] == "character_not_found"
    assert Characters.get_selected_character(scope) == nil
    assert Characters.get_character(scope, own_character.id)
  end

  test "enter treats a malformed character identifier as not found", %{conn: conn} do
    response =
      conn
      |> post(~p"/api/native/v1/characters/not-a-uuid/enter", %{
        protocol_version: 1
      })
      |> json_response(404)

    assert response["error"]["code"] == "character_not_found"
  end

  test "enter rejects an unsupported protocol before selecting the character", %{
    conn: conn,
    scope: scope
  } do
    character = character_fixture(scope, %{name: "OldClient"})

    response =
      conn
      |> post(~p"/api/native/v1/characters/#{character.id}/enter", %{
        protocol_version: 2
      })
      |> json_response(409)

    assert response["error"]["code"] == "protocol_version_mismatch"
    assert response["error"]["details"]["supported"] == 1
    assert Characters.get_selected_character(scope) == nil
  end
end
