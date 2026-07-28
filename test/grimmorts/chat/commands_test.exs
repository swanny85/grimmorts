defmodule Grimmorts.Chat.CommandsTest do
  use ExUnit.Case, async: true

  alias Grimmorts.Chat.Commands

  test "parses invite and chat text without creating atoms from input" do
    assert Commands.parse("/invite Briar") == {:command, :invite, ["Briar"]}
    assert Commands.parse("/group Hold here") == {:command, :group, ["Hold", "here"]}
    assert Commands.parse("Road is clear") == {:message, "Road is clear"}
    assert Commands.parse("/definitely-not-a-command") == {:error, :unknown_command}
  end
end
