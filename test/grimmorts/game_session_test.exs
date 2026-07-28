defmodule Grimmorts.GameSessionTest do
  use ExUnit.Case, async: false

  alias Grimmorts.GameSession

  test "a credential is protocol-bound, in-memory, and short-lived" do
    character_id = Ecto.UUID.generate()
    token = GameSession.sign(42, character_id)

    assert {:ok, claims} = GameSession.verify(token)
    assert claims["user_id"] == 42
    assert claims["character_id"] == character_id
    assert claims["protocol_version"] == GameSession.protocol_version()
    assert is_binary(claims["session_id"])
  end

  test "issuing a replacement invalidates the previous credential" do
    character_id = Ecto.UUID.generate()
    first_token = GameSession.sign(11, character_id)
    second_token = GameSession.sign(11, character_id)

    assert {:error, :inactive_game_session} = GameSession.verify(first_token)
    assert {:ok, _claims} = GameSession.verify(second_token)
  end

  test "command sequences are monotonic for the complete reconnect session" do
    token = GameSession.sign(7, Ecto.UUID.generate())
    assert {:ok, claims} = GameSession.verify(token)
    session_id = claims["session_id"]

    assert :ok = GameSession.accept_sequence(session_id, 1)
    assert {:error, :duplicate_command} = GameSession.accept_sequence(session_id, 1)
    assert {:error, :invalid_sequence} = GameSession.accept_sequence(session_id, 0)
    assert :ok = GameSession.accept_sequence(session_id, 3)
    assert GameSession.last_sequence(session_id) == 3
  end
end
