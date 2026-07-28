defmodule Grimmorts.Simulation.Replay do
  @moduledoc """
  Deterministic replay helpers for simulation regression tests and incident QA.

  A frame is the complete ordered client-command batch for one 20 Hz tick.
  Replaying the same initial state and frames produces the same digest.
  """

  alias Grimmorts.Simulation
  alias Grimmorts.Simulation.Command
  alias Grimmorts.Simulation.State

  @spec run(State.t(), [[Command.t()]]) :: State.t()
  def run(%State{} = initial_state, frames) when is_list(frames) do
    Enum.reduce(frames, initial_state, fn commands, state ->
      commands
      |> Enum.reduce(state, fn command, acc -> Simulation.queue(acc, command) end)
      |> Simulation.step()
    end)
  end

  @spec run_with_digests(State.t(), [[Command.t()]]) :: {State.t(), [String.t()]}
  def run_with_digests(%State{} = initial_state, frames) when is_list(frames) do
    {state, reversed_digests} =
      Enum.reduce(frames, {initial_state, []}, fn commands, {state, digests} ->
        next =
          commands
          |> Enum.reduce(state, fn command, acc -> Simulation.queue(acc, command) end)
          |> Simulation.step()

        {next, [digest(next) | digests]}
      end)

    {state, Enum.reverse(reversed_digests)}
  end

  @spec digest(State.t()) :: String.t()
  def digest(%State{} = state) do
    state
    |> canonical_term()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp canonical_term(state) do
    %{
      tick: state.tick,
      rng_state: state.rng_state,
      next_network_id: state.next_network_id,
      last_client_sequences: state.last_client_sequences |> Enum.sort(),
      entities:
        state.entities
        |> Enum.sort_by(fn {id, _entity} -> id end)
        |> Enum.map(fn {id, entity} ->
          {id,
           entity
           |> Map.from_struct()
           |> Enum.sort()}
        end),
      events: state.events
    }
  end
end
