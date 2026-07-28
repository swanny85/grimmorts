defmodule Grimmorts.ChatTest do
  use Grimmorts.DataCase, async: true

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Chat
  alias Grimmorts.Chat.ModerationRecord

  test "stores immutable authenticated moderation evidence" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    assert {:ok, record} =
             Chat.record_message(:system, %{
               sender_character_id: character.id,
               sender_name: character.name,
               channel: "say",
               body: "The west road is clear.",
               metadata: %{"topic" => "chat:realm"}
             })

    assert %ModerationRecord{} = record
    assert record.sender_character_id == character.id
    assert record.body == "The west road is clear."
    assert record.metadata["topic"] == "chat:realm"
  end

  test "rejects unsupported channels and oversized bodies" do
    scope = user_scope_fixture()
    character = character_fixture(scope)

    assert {:error, changeset} =
             Chat.record_message(:system, %{
               sender_character_id: character.id,
               sender_name: character.name,
               channel: "admin",
               body: String.duplicate("x", 281)
             })

    assert "is invalid" in errors_on(changeset).channel
    assert "should be at most 280 character(s)" in errors_on(changeset).body
  end
end
