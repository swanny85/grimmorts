defmodule GrimmortsWeb.NativeAuth do
  @moduledoc """
  Authenticates native JSON API requests with a revocable bearer credential.
  """

  @behaviour Plug

  import Plug.Conn

  alias Grimmorts.Accounts
  alias Grimmorts.Accounts.Scope
  alias GrimmortsWeb.NativeApiJSON

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    with {:ok, token} <- bearer_token(get_req_header(conn, "authorization")),
         {user, _inserted_at} <- Accounts.get_user_by_native_session_token(token) do
      conn
      |> assign(:current_scope, Scope.for_user(user))
      |> assign(:native_session_token, token)
    else
      _reason -> unauthorized(conn)
    end
  end

  defp bearer_token([authorization]) do
    case String.split(authorization, " ", parts: 2, trim: true) do
      [scheme, token] when token != "" ->
        if String.downcase(scheme) == "bearer", do: {:ok, token}, else: :error

      _parts ->
        :error
    end
  end

  defp bearer_token(_headers), do: :error

  defp unauthorized(conn) do
    conn
    |> put_resp_header("www-authenticate", "Bearer")
    |> put_status(:unauthorized)
    |> Phoenix.Controller.json(
      NativeApiJSON.error(:unauthorized, "A valid native session token is required.")
    )
    |> halt()
  end
end
