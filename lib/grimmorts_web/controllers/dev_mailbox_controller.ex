defmodule GrimmortsWeb.DevMailboxController do
  use GrimmortsWeb, :controller

  def show(conn, _params) do
    redirect(
      conn,
      external:
        Application.get_env(
          :grimmorts,
          :development_mailbox_url,
          "http://localhost:8025"
        )
    )
  end
end
