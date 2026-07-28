defmodule Grimmorts.Realtime.SessionRegistryTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Realtime.SessionRegistry

  test "only one channel owns a character and a reconnect replaces the old channel" do
    character_id = Ecto.UUID.generate()
    session_id = "session-" <> Ecto.UUID.generate()
    replacement = spawn(fn -> Process.sleep(:infinity) end)

    assert :ok = SessionRegistry.claim(character_id, session_id, self())
    assert SessionRegistry.active?(character_id)
    assert :ok = SessionRegistry.claim(character_id, session_id, replacement)
    assert_receive {:game_session_replaced, ^session_id}

    assert :ok = SessionRegistry.release(character_id, session_id, replacement)
    refute SessionRegistry.active?(character_id)
    Process.exit(replacement, :kill)
  end

  test "an unrelated live session cannot seize a character" do
    character_id = Ecto.UUID.generate()

    assert :ok = SessionRegistry.claim(character_id, "first", self())

    assert {:error, :character_session_active} =
             SessionRegistry.claim(character_id, "second", self())

    assert :ok = SessionRegistry.release(character_id, "first", self())
  end

  test "forwards domain notifications to the active gameplay channel" do
    character_id = Ecto.UUID.generate()

    assert :ok = SessionRegistry.claim(character_id, "active", self())
    assert :ok = SessionRegistry.notify(character_id, :party_membership_changed)
    assert_receive :party_membership_changed

    assert :ok = SessionRegistry.release(character_id, "active", self())
    assert :ok = SessionRegistry.notify(character_id, :ignored_after_release)
    refute_receive :ignored_after_release
  end
end
