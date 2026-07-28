# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :grimmorts, :scopes,
  user: [
    default: true,
    module: Grimmorts.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: Grimmorts.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :grimmorts,
  ecto_repos: [Grimmorts.Repo],
  generators: [timestamp_type: :utc_datetime],
  zone_leases_enabled: false,
  channel_checkpoints_enabled: true

config :grimmorts, Grimmorts.NativeLoginRateLimiter,
  window_ms: 60_000,
  ip_limit: 30,
  email_limit: 10

config :grimmorts, Oban,
  repo: Grimmorts.Repo,
  queues: [default: 10, mailers: 5, economy: 5],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 86_400}
  ]

# Configures the endpoint
config :grimmorts, GrimmortsWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: GrimmortsWeb.ErrorHTML, json: GrimmortsWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Grimmorts.PubSub,
  live_view: [signing_salt: "h6be5iid"]

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :grimmorts, Grimmorts.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  grimmorts: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.7",
  grimmorts: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configures Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
