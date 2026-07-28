defmodule Mix.Tasks.Grimmorts.LoadTest do
  use Mix.Task

  @shortdoc "Runs a deterministic multi-zone simulation capacity test"

  @moduledoc """
  Runs the pure authoritative simulation without network or database overhead.

      mix grimmorts.load_test --players 1000 --seconds 1800

  For a quick development smoke test:

      mix grimmorts.load_test --players 120 --seconds 5
  """

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.World.StarterZone

  @impl true
  def run(args) do
    Mix.Task.run("app.start")

    {options, _remaining, _invalid} =
      OptionParser.parse(args,
        strict: [players: :integer, seconds: :integer],
        aliases: [p: :players, s: :seconds]
      )

    players = Keyword.get(options, :players, 1_000)
    seconds = Keyword.get(options, :seconds, 1_800)
    validate_positive!(:players, players)
    validate_positive!(:seconds, seconds)

    zone_count = ceil(players / 60)
    maximum_zone_population = ceil(players / zone_count)

    durations =
      1..zone_count
      |> Task.async_stream(
        fn zone_number ->
          run_zone(zone_number, zone_population(players, zone_count, zone_number), seconds)
        end,
        timeout: :infinity,
        max_concurrency: System.schedulers_online()
      )
      |> Enum.flat_map(fn {:ok, zone_durations} -> zone_durations end)
      |> Enum.sort()

    p99 = percentile(durations, 0.99)
    average = Enum.sum(durations) / max(length(durations), 1)

    Mix.shell().info(
      "zones=#{zone_count} players=#{players} max_zone_players=#{maximum_zone_population} " <>
        "ticks=#{length(durations)} " <>
        "average_ms=#{Float.round(average / 1_000, 3)} " <>
        "p99_ms=#{Float.round(p99 / 1_000, 3)}"
    )

    if p99 >= 25_000 do
      Mix.raise("p99 tick time exceeded the 25ms budget")
    end
  end

  defp run_zone(zone_number, players_per_zone, seconds) do
    state =
      Enum.reduce(1..players_per_zone, StarterZone.build("load-#{zone_number}"), fn index, acc ->
        id = 10_000 + index

        player =
          StarterZone.player(id, %{
            name: "Bot#{zone_number}-#{index}",
            class_id:
              Enum.at(~w(vanguard cleric rogue ranger wizard druid enchanter), rem(index, 7))
          })

        Simulation.add_entity(acc, player)
      end)

    tick_count = seconds * 20

    {_state, durations} =
      Enum.reduce(1..tick_count, {state, []}, fn tick, {current, durations} ->
        current =
          if rem(tick, 20) == 1 do
            queue_movements(current, zone_number, tick)
          else
            current
          end

        started = System.monotonic_time(:microsecond)
        next = Simulation.step(current)
        duration = System.monotonic_time(:microsecond) - started
        {next, [duration | durations]}
      end)

    durations
  end

  defp zone_population(players, zone_count, zone_number) do
    minimum = div(players, zone_count)
    overflow = rem(players, zone_count)
    minimum + if zone_number <= overflow, do: 1, else: 0
  end

  defp validate_positive!(_name, value) when is_integer(value) and value > 0, do: :ok

  defp validate_positive!(name, value) do
    Mix.raise("--#{name} must be a positive integer, got: #{inspect(value)}")
  end

  defp queue_movements(state, zone_number, tick) do
    state.entities
    |> Map.values()
    |> Enum.filter(&(&1.kind == :player))
    |> Enum.reduce(state, fn entity, acc ->
      command =
        %Command{
          actor_id: entity.id,
          type: :move_to,
          client_seq: tick,
          payload: %{
            "x" => rem(entity.id * 137 + tick * 11 + zone_number, 30_000) - 15_000,
            "z" => rem(entity.id * 71 + tick * 17, 60_000) - 30_000
          }
        }

      Simulation.queue(acc, command)
    end)
  end

  defp percentile([], _percentile), do: 0

  defp percentile(values, percentile) do
    index = min(floor(length(values) * percentile), length(values) - 1)
    Enum.at(values, index)
  end
end
