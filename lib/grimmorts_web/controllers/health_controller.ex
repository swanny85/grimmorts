defmodule GrimmortsWeb.HealthController do
  use GrimmortsWeb, :controller

  def show(conn, _params) do
    json(conn, %{status: "ok"})
  end
end
