defmodule Grimmorts.Realtime.FrameHistory do
  @moduledoc """
  Keeps a bounded five-second history of authoritative zone frames.

  Entries are de-duplicated by server tick because every subscribed channel may
  observe the same PubSub broadcast.
  """

  use GenServer

  @history_ms 5_000
  @max_frames 50

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec record(map()) :: :ok
  def record(%{instance_id: instance_id, server_tick: server_tick} = snapshot)
      when is_binary(instance_id) and is_integer(server_tick) do
    GenServer.call(__MODULE__, {:record, instance_id, server_tick, snapshot})
  end

  @spec since(String.t(), non_neg_integer()) :: {:ok, [map()]} | :miss
  def since(instance_id, server_tick)
      when is_binary(instance_id) and is_integer(server_tick) and server_tick >= 0 do
    GenServer.call(__MODULE__, {:since, instance_id, server_tick})
  end

  @doc """
  Returns the greatest tick ever recorded for an instance in this runtime.

  Zone processes use this high-water mark after a supervisor restart so ticks
  and reward identifiers cannot move backwards while connected channels
  recover in place.
  """
  @spec latest_tick(String.t()) :: non_neg_integer() | nil
  def latest_tick(instance_id) when is_binary(instance_id) do
    GenServer.call(__MODULE__, {:latest_tick, instance_id})
  end

  @impl true
  def init(_opts), do: {:ok, %{frames: %{}, high_watermarks: %{}}}

  @impl true
  def handle_call({:record, instance_id, server_tick, snapshot}, _from, state) do
    now = System.monotonic_time(:millisecond)
    frames = Map.get(state.frames, instance_id, [])

    frames =
      [
        {server_tick, now, snapshot}
        | Enum.reject(frames, fn {tick, _, _} -> tick == server_tick end)
      ]
      |> prune(now)

    next_state = %{
      state
      | frames: Map.put(state.frames, instance_id, frames),
        high_watermarks:
          Map.update(
            state.high_watermarks,
            instance_id,
            server_tick,
            &max(&1, server_tick)
          )
    }

    {:reply, :ok, next_state}
  end

  @impl true
  def handle_call({:since, instance_id, server_tick}, _from, state) do
    now = System.monotonic_time(:millisecond)
    frames = state.frames |> Map.get(instance_id, []) |> prune(now)
    next_state = %{state | frames: Map.put(state.frames, instance_id, frames)}

    reply =
      case Enum.sort_by(frames, &elem(&1, 0)) do
        [] ->
          :miss

        sorted ->
          {oldest_tick, _, _} = hd(sorted)
          {newest_tick, _, _} = List.last(sorted)

          if server_tick >= oldest_tick - 2 and server_tick <= newest_tick do
            snapshots =
              sorted
              |> Enum.filter(fn {tick, _, _} -> tick > server_tick end)
              |> Enum.map(&elem(&1, 2))

            {:ok, snapshots}
          else
            :miss
          end
      end

    {:reply, reply, next_state}
  end

  def handle_call({:latest_tick, instance_id}, _from, state) do
    {:reply, Map.get(state.high_watermarks, instance_id), state}
  end

  defp prune(frames, now) do
    frames
    |> Enum.filter(fn {_tick, recorded_at, _snapshot} -> now - recorded_at <= @history_ms end)
    |> Enum.sort_by(&elem(&1, 0), :desc)
    |> Enum.take(@max_frames)
  end
end
