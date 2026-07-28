defmodule Grimmorts.Realtime.SessionRegistry do
  @moduledoc """
  Enforces one live authoritative gameplay channel per character.

  Reconnects using the same active session replace the stale channel. A newly
  issued session also supersedes an older channel, while an unrelated session
  cannot claim a character that is already active.
  """

  use GenServer

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec claim(Ecto.UUID.t(), String.t(), pid()) ::
          :ok | {:error, :character_session_active}
  def claim(character_id, session_id, channel_pid)
      when is_binary(character_id) and is_binary(session_id) and is_pid(channel_pid) do
    GenServer.call(__MODULE__, {:claim, character_id, session_id, channel_pid})
  end

  @spec release(Ecto.UUID.t(), String.t(), pid()) :: :ok
  def release(character_id, session_id, channel_pid)
      when is_binary(character_id) and is_binary(session_id) and is_pid(channel_pid) do
    GenServer.call(__MODULE__, {:release, character_id, session_id, channel_pid})
  end

  @spec supersede(Ecto.UUID.t(), String.t()) :: :ok
  def supersede(character_id, replacement_session_id)
      when is_binary(character_id) and is_binary(replacement_session_id) do
    GenServer.call(__MODULE__, {:supersede, character_id, replacement_session_id})
  end

  @spec active?(Ecto.UUID.t()) :: boolean()
  def active?(character_id) when is_binary(character_id) do
    GenServer.call(__MODULE__, {:active?, character_id})
  end

  @spec owner?(Ecto.UUID.t(), String.t(), pid()) :: boolean()
  def owner?(character_id, session_id, channel_pid)
      when is_binary(character_id) and is_binary(session_id) and is_pid(channel_pid) do
    GenServer.call(__MODULE__, {:owner?, character_id, session_id, channel_pid})
  end

  @spec notify(Ecto.UUID.t(), term()) :: :ok
  def notify(character_id, message) when is_binary(character_id) do
    GenServer.cast(__MODULE__, {:notify, character_id, message})
  end

  @impl true
  def init(_opts), do: {:ok, %{entries: %{}, monitors: %{}}}

  @impl true
  def handle_call({:claim, character_id, session_id, channel_pid}, _from, state) do
    case Map.get(state.entries, character_id) do
      nil ->
        {:reply, :ok, put_entry(state, character_id, session_id, channel_pid)}

      %{session_id: ^session_id, pid: ^channel_pid} ->
        {:reply, :ok, state}

      %{session_id: ^session_id} = existing ->
        send(existing.pid, {:game_session_replaced, session_id})

        state =
          state
          |> delete_entry(character_id)
          |> put_entry(character_id, session_id, channel_pid)

        {:reply, :ok, state}

      _other_session ->
        {:reply, {:error, :character_session_active}, state}
    end
  end

  def handle_call(
        {:release, character_id, session_id, channel_pid},
        _from,
        state
      ) do
    next_state =
      case Map.get(state.entries, character_id) do
        %{session_id: ^session_id, pid: ^channel_pid} -> delete_entry(state, character_id)
        _other -> state
      end

    {:reply, :ok, next_state}
  end

  def handle_call({:supersede, character_id, replacement_session_id}, _from, state) do
    next_state =
      case Map.get(state.entries, character_id) do
        %{session_id: ^replacement_session_id} ->
          state

        nil ->
          state

        existing ->
          send(existing.pid, {:game_session_replaced, replacement_session_id})
          delete_entry(state, character_id)
      end

    {:reply, :ok, next_state}
  end

  def handle_call({:active?, character_id}, _from, state) do
    {:reply, Map.has_key?(state.entries, character_id), state}
  end

  def handle_call({:owner?, character_id, session_id, channel_pid}, _from, state) do
    owned? =
      match?(
        %{session_id: ^session_id, pid: ^channel_pid},
        Map.get(state.entries, character_id)
      )

    {:reply, owned?, state}
  end

  @impl true
  def handle_cast({:notify, character_id, message}, state) do
    case Map.get(state.entries, character_id) do
      %{pid: pid} -> send(pid, message)
      nil -> :ok
    end

    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, reference, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, reference) do
      {nil, _monitors} ->
        {:noreply, state}

      {character_id, monitors} ->
        {:noreply,
         %{
           state
           | entries: Map.delete(state.entries, character_id),
             monitors: monitors
         }}
    end
  end

  defp put_entry(state, character_id, session_id, channel_pid) do
    reference = Process.monitor(channel_pid)

    %{
      state
      | entries:
          Map.put(state.entries, character_id, %{
            session_id: session_id,
            pid: channel_pid,
            monitor: reference
          }),
        monitors: Map.put(state.monitors, reference, character_id)
    }
  end

  defp delete_entry(state, character_id) do
    case Map.pop(state.entries, character_id) do
      {nil, _entries} ->
        state

      {%{monitor: reference}, entries} ->
        Process.demonitor(reference, [:flush])
        %{state | entries: entries, monitors: Map.delete(state.monitors, reference)}
    end
  end
end
