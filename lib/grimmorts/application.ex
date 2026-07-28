defmodule Grimmorts.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      GrimmortsWeb.Telemetry,
      Grimmorts.Repo,
      {Oban, Application.fetch_env!(:grimmorts, Oban)},
      {DNSCluster, query: Application.get_env(:grimmorts, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Grimmorts.PubSub},
      GrimmortsWeb.Presence,
      Grimmorts.Realtime.SessionRegistry,
      Grimmorts.NativeLoginRateLimiter,
      Grimmorts.GameSession,
      Grimmorts.Realtime.FrameHistory,
      {Task.Supervisor, name: Grimmorts.Realtime.TaskSupervisor},
      Grimmorts.Content,
      {Registry,
       keys: :unique, name: Grimmorts.World.ZoneRegistry, partitions: System.schedulers_online()},
      Grimmorts.World.ZoneSupervisor,
      Grimmorts.World.Manager,
      # Start to serve requests, typically the last entry
      GrimmortsWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Grimmorts.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    GrimmortsWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
