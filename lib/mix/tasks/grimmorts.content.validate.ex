defmodule Mix.Tasks.Grimmorts.Content.Validate do
  use Mix.Task

  @shortdoc "Validates all versioned game content documents"

  @impl true
  def run(_args) do
    Mix.Task.run("app.start")

    case Grimmorts.Content.reload() do
      :ok -> Mix.shell().info("game content #{Grimmorts.Content.version()} is valid")
      {:error, reason} -> Mix.raise("game content is invalid: #{inspect(reason)}")
    end
  end
end
