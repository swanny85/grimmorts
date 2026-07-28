defmodule Grimmorts.Repo do
  use Ecto.Repo,
    otp_app: :grimmorts,
    adapter: Ecto.Adapters.Postgres
end
