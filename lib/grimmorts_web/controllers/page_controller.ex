defmodule GrimmortsWeb.PageController do
  use GrimmortsWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
