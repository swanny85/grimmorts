defmodule GrimmortsWeb.NativeCharacterController do
  use GrimmortsWeb, :controller

  alias Grimmorts.{Characters, GameBootstrap, GameSession}
  alias GrimmortsWeb.{GameApiJSON, NativeApiJSON}

  def index(conn, _params) do
    json(conn, NativeApiJSON.roster(characters(conn)))
  end

  def create(conn, %{"character" => character_params}) when is_map(character_params) do
    case Characters.create_character(conn.assigns.current_scope, character_params) do
      {:ok, character} ->
        conn
        |> put_status(:created)
        |> json(NativeApiJSON.roster(characters(conn), character))

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(
          NativeApiJSON.error(
            :validation_failed,
            "The character could not be created.",
            NativeApiJSON.changeset_errors(changeset)
          )
        )
    end
  end

  def create(conn, _params) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(
      NativeApiJSON.error(
        :character_required,
        "Character attributes are required."
      )
    )
  end

  def enter(conn, %{"id" => id} = params) do
    with :ok <- validate_protocol_version(params["protocol_version"]),
         character when not is_nil(character) <-
           Characters.get_character(conn.assigns.current_scope, id),
         {:ok, selected_character} <-
           Characters.select_character(conn.assigns.current_scope, character.id) do
      state = GameBootstrap.for_character(conn.assigns.current_scope, selected_character)
      token = GameSession.sign(conn.assigns.current_scope.user.id, selected_character.id)

      json(
        conn,
        NativeApiJSON.game_session(token, GameApiJSON.bootstrap(state))
      )
    else
      nil ->
        conn
        |> put_status(:not_found)
        |> json(
          NativeApiJSON.error(
            :character_not_found,
            "That character does not belong to this account."
          )
        )

      {:error, :protocol_version_mismatch} ->
        conn
        |> put_status(:conflict)
        |> json(
          NativeApiJSON.error(
            :protocol_version_mismatch,
            "The native client protocol version is not supported.",
            %{supported: GameSession.protocol_version()}
          )
        )

      {:error, _changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(
          NativeApiJSON.error(
            :character_selection_failed,
            "The character could not be selected."
          )
        )
    end
  end

  defp characters(conn) do
    Characters.list_characters(conn.assigns.current_scope)
  end

  defp validate_protocol_version(nil), do: :ok

  defp validate_protocol_version(version) when is_binary(version) do
    case Integer.parse(version) do
      {parsed, ""} -> validate_protocol_version(parsed)
      _other -> {:error, :protocol_version_mismatch}
    end
  end

  defp validate_protocol_version(version) when is_integer(version) do
    if version == GameSession.protocol_version(),
      do: :ok,
      else: {:error, :protocol_version_mismatch}
  end

  defp validate_protocol_version(_version), do: {:error, :protocol_version_mismatch}
end
