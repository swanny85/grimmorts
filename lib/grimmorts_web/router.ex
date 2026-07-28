defmodule GrimmortsWeb.Router do
  use GrimmortsWeb, :router

  import GrimmortsWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html", "json"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {GrimmortsWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :native_authenticated_api do
    plug GrimmortsWeb.NativeAuth
  end

  scope "/", GrimmortsWeb do
    pipe_through :browser

    get "/", PageController, :home
  end

  scope "/", GrimmortsWeb do
    pipe_through :api

    get "/healthz", HealthController, :show
  end

  scope "/api/native/v1", GrimmortsWeb do
    pipe_through :api

    post "/session", NativeSessionController, :create
  end

  scope "/api/native/v1", GrimmortsWeb do
    pipe_through [:api, :native_authenticated_api]

    get "/session", NativeSessionController, :show
    delete "/session", NativeSessionController, :delete
    get "/characters", NativeCharacterController, :index
    post "/characters", NativeCharacterController, :create
    post "/characters/:id/enter", NativeCharacterController, :enter
  end

  # Other scopes may use custom stacks.
  # scope "/api", GrimmortsWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:grimmorts, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: GrimmortsWeb.Telemetry
      get "/mailbox", GrimmortsWeb.DevMailboxController, :show
    end
  end

  ## Authentication routes

  scope "/", GrimmortsWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{GrimmortsWeb.UserAuth, :require_authenticated}] do
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
      live "/characters", CharacterLive, :index
      live "/game", GameLive, :index
    end

    post "/users/update-password", UserSessionController, :update_password

    get "/api/game/bootstrap", GameApiController, :show
    get "/api/game/recruiter", GameApiController, :recruiter
    post "/api/game/hirelings", GameApiController, :recruit_hireling
    delete "/api/game/hirelings/:id", GameApiController, :dismiss_hireling
    post "/api/game/items/:id/move", GameApiController, :move_item
    post "/api/game/loot/:id/decision", GameApiController, :loot_decision
    post "/api/game/public-loot/:id/claim", GameApiController, :claim_public_loot
    post "/api/game/bags/:id/drop", GameApiController, :drop_bag
    delete "/api/game/bags/:id", GameApiController, :destroy_bag
  end

  scope "/", GrimmortsWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{GrimmortsWeb.UserAuth, :mount_current_scope}] do
      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
