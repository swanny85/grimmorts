defmodule GrimmortsWeb.HealthControllerTest do
  use GrimmortsWeb.ConnCase

  test "GET /healthz returns a successful liveness response", %{conn: conn} do
    conn = get(conn, ~p"/healthz")

    assert %{"status" => "ok"} = json_response(conn, 200)
  end
end
