defmodule GrimmortsWeb.GameSocket do
  use Phoenix.Socket

  alias Grimmorts.GameSession

  channel "zone:*", GrimmortsWeb.GameChannel
  channel "chat:*", GrimmortsWeb.ChatChannel

  @impl true
  def connect(%{"token" => token, "protocol_version" => requested_version}, socket, _connect_info) do
    with {:ok, protocol_version} <- parse_protocol_version(requested_version),
         true <- protocol_version == GameSession.protocol_version(),
         {:ok, claims} <- GameSession.verify(token),
         %{
           "user_id" => user_id,
           "character_id" => character_id,
           "session_id" => session_id,
           "protocol_version" => ^protocol_version
         } <- claims,
         true <- is_integer(user_id) and is_binary(character_id) and is_binary(session_id) do
      {:ok,
       socket
       |> assign(:user_id, user_id)
       |> assign(:character_id, character_id)
       |> assign(:game_session_id, session_id)
       |> assign(:protocol_version, protocol_version)}
    else
      _reason -> :error
    end
  end

  def connect(_params, _socket, _connect_info), do: :error

  @impl true
  def id(socket), do: "game_character:#{socket.assigns.character_id}"

  defp parse_protocol_version(version) when is_integer(version), do: {:ok, version}

  defp parse_protocol_version(version) when is_binary(version) do
    case Integer.parse(version) do
      {parsed, ""} -> {:ok, parsed}
      _other -> {:error, :invalid_protocol_version}
    end
  end

  defp parse_protocol_version(_version), do: {:error, :invalid_protocol_version}
end
