defmodule GrimmortsWeb.GameSocketTest do
  use ExUnit.Case, async: false

  import Phoenix.ChannelTest

  alias Grimmorts.GameSession
  alias GrimmortsWeb.GameSocket

  @endpoint GrimmortsWeb.Endpoint

  test "connects only with an active token at the requested protocol version" do
    character_id = Ecto.UUID.generate()
    token = GameSession.sign(22, character_id)

    assert {:ok, socket} =
             connect(GameSocket, %{
               "token" => token,
               "protocol_version" => GameSession.protocol_version()
             })

    assert socket.assigns.user_id == 22
    assert socket.assigns.character_id == character_id
    assert is_binary(socket.assigns.game_session_id)

    assert :error =
             connect(GameSocket, %{
               "token" => token,
               "protocol_version" => GameSession.protocol_version() + 1
             })
  end

  test "rejects a token revoked by a newer selected-character session" do
    character_id = Ecto.UUID.generate()
    stale_token = GameSession.sign(22, character_id)
    _replacement_token = GameSession.sign(22, character_id)

    assert :error =
             connect(GameSocket, %{
               "token" => stale_token,
               "protocol_version" => GameSession.protocol_version()
             })
  end
end
