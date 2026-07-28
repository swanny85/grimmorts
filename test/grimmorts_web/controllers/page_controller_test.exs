defmodule GrimmortsWeb.PageControllerTest do
  use GrimmortsWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Your name will be"
  end
end
