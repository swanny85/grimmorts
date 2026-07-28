defmodule GrimmortsWeb.Presence do
  @moduledoc """
  Realm-wide online character presence.

  Spatial visibility and party markers still come from the authoritative zone
  simulation; Presence is reserved for low-frequency online/session metadata.
  """

  use Phoenix.Presence,
    otp_app: :grimmorts,
    pubsub_server: Grimmorts.PubSub
end
