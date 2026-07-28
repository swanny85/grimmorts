defmodule GrimmortsWeb.CharacterLiveTest do
  use GrimmortsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Grimmorts.Characters

  setup :register_and_log_in_user

  test "requires an authenticated user", %{conn: conn} do
    conn = delete_session(conn, :user_token)

    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(conn, ~p"/characters")
  end

  test "renders the eight-slot roster and creates a character", %{conn: conn, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/characters")

    assert has_element?(view, "#character-roster-page")
    assert has_element?(view, "#character-form")
    assert has_element?(view, "#roster-capacity")

    view
    |> form("#character-form",
      character: %{name: "Ashenward", class_key: "vanguard"}
    )
    |> render_submit()

    assert has_element?(view, ~s([data-character-name="Ashenward"]))
    assert [character] = Characters.list_characters(scope)
    assert has_element?(view, "#select-character-#{character.id}")
  end

  test "selects and deletes an owned character", %{conn: conn, scope: scope} do
    {:ok, character} =
      Characters.create_character(scope, %{name: "Emberlyn", class_key: "wizard"})

    {:ok, view, _html} = live(conn, ~p"/characters")

    view
    |> element("#select-character-#{character.id}")
    |> render_click()

    assert has_element?(view, "#selected-#{character.id}")

    assert has_element?(
             view,
             "#enter-realm-character-#{character.id}[href='/game']",
             "Enter realm"
           )

    refute has_element?(view, "#select-character-#{character.id}")

    view
    |> element("#delete-character-#{character.id}")
    |> render_click()

    refute has_element?(view, "#characters-#{character.id}")
    assert Characters.list_characters(scope) == []
  end
end
