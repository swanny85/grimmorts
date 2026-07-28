defmodule GrimmortsWeb.NativeSessionControllerTest do
  use GrimmortsWeb.ConnCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.{Accounts, Characters, NativeLoginRateLimiter}
  alias Grimmorts.Accounts.Scope

  setup %{conn: conn} do
    :ok = NativeLoginRateLimiter.reset()
    on_exit(fn -> NativeLoginRateLimiter.reset() end)

    user =
      user_fixture()
      |> set_password()

    scope = Scope.for_user(user)
    character = character_fixture(scope, %{name: "NativeAster", class_key: "wizard"})

    %{
      conn: accept_json(conn),
      user: user,
      scope: scope,
      character: character
    }
  end

  test "password login returns a bearer token and native roster metadata", %{
    conn: conn,
    user: user,
    character: character
  } do
    response =
      conn
      |> post(~p"/api/native/v1/session", %{
        email: user.email,
        password: valid_user_password()
      })
      |> json_response(200)

    token = response["session"]["token"]

    assert response["api_version"] == 1
    assert response["account"]["email"] == user.email
    assert response["account"]["confirmed"]
    assert response["session"]["authenticated"]
    assert is_binary(token)
    assert response["roster_capacity"] == 8
    assert response["selected_character_id"] == nil
    assert Enum.map(response["characters"], & &1["id"]) == [character.id]
    assert Enum.map(response["classes"], & &1["id"]) == Characters.Character.classes()
    assert length(Enum.find(response["classes"], &(&1["id"] == "wizard"))["abilities"]) == 4

    assert {authenticated_user, _inserted_at} =
             Accounts.get_user_by_native_session_token(token)

    assert authenticated_user.id == user.id
  end

  test "password login rejects invalid or incomplete credentials without user enumeration", %{
    conn: conn,
    user: user
  } do
    invalid =
      conn
      |> post(~p"/api/native/v1/session", %{
        email: user.email,
        password: "definitely not the password"
      })

    assert invalid.status == 401
    assert get_resp_header(invalid, "www-authenticate") == ["Bearer"]
    assert json_response(invalid, 401)["error"]["code"] == "invalid_credentials"

    incomplete =
      conn
      |> recycle()
      |> accept_json()
      |> post(~p"/api/native/v1/session", %{email: user.email})

    assert json_response(incomplete, 401)["error"]["code"] == "invalid_credentials"
  end

  test "password login returns a generic throttled response before BCrypt", %{
    conn: conn,
    user: user
  } do
    %{email_limit: email_limit, window_ms: window_ms} =
      NativeLoginRateLimiter.limits()

    Enum.each(1..email_limit, fn attempt ->
      email =
        if rem(attempt, 2) == 0,
          do: String.upcase(user.email),
          else: " #{user.email} "

      assert :ok =
               NativeLoginRateLimiter.check_and_record(
                 conn.remote_ip,
                 email
               )
    end)

    throttled =
      conn
      |> post(~p"/api/native/v1/session", %{
        email: user.email,
        password: valid_user_password()
      })

    assert throttled.status == 429
    assert [retry_after] = get_resp_header(throttled, "retry-after")
    assert {retry_after_seconds, ""} = Integer.parse(retry_after)
    assert retry_after_seconds in 1..ceil(window_ms / 1_000)

    assert json_response(throttled, 429) == %{
             "error" => %{
               "code" => "rate_limited",
               "details" => %{},
               "message" => "Too many authentication attempts. Try again later."
             }
           }
  end

  test "session show authenticates the bearer token without returning it", %{
    conn: conn,
    user: user,
    character: character
  } do
    token = Accounts.generate_native_session_token(user)

    response =
      conn
      |> authorize(token)
      |> get(~p"/api/native/v1/session")
      |> json_response(200)

    assert response["account"]["id"] == user.id
    assert response["session"] == %{"authenticated" => true}
    assert hd(response["characters"])["id"] == character.id
  end

  test "logout revokes only the presented native session", %{conn: conn, user: user} do
    token = Accounts.generate_native_session_token(user)
    other_token = Accounts.generate_native_session_token(user)

    logout_conn =
      conn
      |> authorize(token)
      |> delete(~p"/api/native/v1/session")

    assert json_response(logout_conn, 200) == %{
             "api_version" => 1,
             "status" => "logged_out"
           }

    assert Accounts.get_user_by_native_session_token(token) == nil

    assert {authenticated_user, _inserted_at} =
             Accounts.get_user_by_native_session_token(other_token)

    assert authenticated_user.id == user.id

    rejected =
      logout_conn
      |> recycle()
      |> accept_json()
      |> authorize(token)
      |> get(~p"/api/native/v1/session")

    assert rejected.status == 401
    assert json_response(rejected, 401)["error"]["code"] == "unauthorized"
  end

  test "authenticated routes reject missing and malformed bearer credentials", %{conn: conn} do
    missing = get(conn, ~p"/api/native/v1/session")
    assert missing.status == 401
    assert get_resp_header(missing, "www-authenticate") == ["Bearer"]

    malformed =
      conn
      |> recycle()
      |> accept_json()
      |> put_req_header("authorization", "Bearer not-base64")
      |> get(~p"/api/native/v1/session")

    assert malformed.status == 401
  end

  defp accept_json(conn), do: put_req_header(conn, "accept", "application/json")

  defp authorize(conn, token) do
    put_req_header(conn, "authorization", "Bearer #{token}")
  end
end
