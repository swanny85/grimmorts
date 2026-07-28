defmodule GrimmortsWeb.DevMailboxControllerTest do
  use GrimmortsWeb.ConnCase, async: true

  alias GrimmortsWeb.DevMailboxController

  test "redirects the development mailbox to Mailpit", %{conn: conn} do
    conn = DevMailboxController.show(conn, %{})

    assert redirected_to(conn) == "http://localhost:8025"
  end
end
