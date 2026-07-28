defmodule GrimmortsWeb.NativeSessionController do
  @moduledoc """
  Owns password-backed native client sessions.

  Native registration and magic-link exchange intentionally remain future API
  work; passwordless account creation and confirmation continue through the
  existing browser authentication flow.
  """

  use GrimmortsWeb, :controller

  alias Grimmorts.{Accounts, Characters, NativeLoginRateLimiter}
  alias GrimmortsWeb.NativeApiJSON

  def create(conn, %{"email" => email, "password" => password})
      when is_binary(email) and is_binary(password) do
    case NativeLoginRateLimiter.check_and_record(conn.remote_ip, email) do
      :ok ->
        authenticate(conn, email, password)

      {:error, {:rate_limited, retry_after}} ->
        rate_limited(conn, retry_after)
    end
  end

  def create(conn, _params), do: unauthorized(conn)

  def show(conn, _params) do
    scope = conn.assigns.current_scope
    json(conn, NativeApiJSON.session(scope.user, Characters.list_characters(scope)))
  end

  def delete(conn, _params) do
    :ok = Accounts.delete_native_session_token(conn.assigns.native_session_token)
    json(conn, %{api_version: 1, status: "logged_out"})
  end

  defp authenticate(conn, email, password) do
    case Accounts.get_user_by_email_and_password(email, password) do
      nil ->
        unauthorized(conn)

      user ->
        token = Accounts.generate_native_session_token(user)
        characters = Characters.list_characters(Accounts.Scope.for_user(user))
        json(conn, NativeApiJSON.session(user, characters, token))
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> put_status(:unauthorized)
    |> json(
      NativeApiJSON.error(
        :invalid_credentials,
        "The email or password is invalid."
      )
    )
  end

  defp rate_limited(conn, retry_after) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after))
    |> put_status(:too_many_requests)
    |> json(
      NativeApiJSON.error(
        :rate_limited,
        "Too many authentication attempts. Try again later."
      )
    )
  end
end
