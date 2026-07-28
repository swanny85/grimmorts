defmodule Grimmorts.GameSession do
  @moduledoc """
  Issues short-lived, in-memory socket credentials for one selected character.

  The Phoenix token prevents tampering while this process keeps the session
  identifier live only in the current application boot. Issuing a new token
  revokes the previous token for that character and asks an existing gameplay
  channel to yield before the replacement connects.
  """

  use GenServer

  alias Grimmorts.Realtime.SessionRegistry

  @salt "game socket v1"
  @max_age 3_600
  @protocol_version 1
  @cleanup_interval :timer.minutes(1)

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec protocol_version() :: pos_integer()
  def protocol_version, do: @protocol_version

  @spec expires_in_seconds() :: pos_integer()
  def expires_in_seconds, do: @max_age

  @spec sign(pos_integer(), Ecto.UUID.t()) :: String.t()
  def sign(user_id, character_id)
      when is_integer(user_id) and is_binary(character_id) do
    claims = GenServer.call(__MODULE__, {:issue, user_id, character_id})
    Phoenix.Token.sign(GrimmortsWeb.Endpoint, @salt, claims)
  end

  @spec verify(String.t()) :: {:ok, map()} | {:error, term()}
  def verify(token) when is_binary(token) do
    with {:ok, claims} <-
           Phoenix.Token.verify(GrimmortsWeb.Endpoint, @salt, token, max_age: @max_age),
         :ok <- GenServer.call(__MODULE__, {:validate, claims}) do
      {:ok, claims}
    end
  end

  def verify(_token), do: {:error, :invalid_token}

  @spec accept_sequence(String.t(), non_neg_integer()) ::
          :ok | {:error, :duplicate_command | :invalid_sequence | :inactive_game_session}
  def accept_sequence(session_id, sequence)
      when is_binary(session_id) and is_integer(sequence) and sequence > 0 do
    GenServer.call(__MODULE__, {:accept_sequence, session_id, sequence})
  end

  def accept_sequence(_session_id, _sequence), do: {:error, :invalid_sequence}

  @spec last_sequence(String.t()) :: non_neg_integer()
  def last_sequence(session_id) when is_binary(session_id) do
    GenServer.call(__MODULE__, {:last_sequence, session_id})
  end

  @spec revoke(String.t()) :: :ok
  def revoke(session_id) when is_binary(session_id) do
    GenServer.call(__MODULE__, {:revoke, session_id})
  end

  @impl true
  def init(_opts) do
    schedule_cleanup()
    {:ok, %{sessions: %{}, by_character: %{}}}
  end

  @impl true
  def handle_call({:issue, user_id, character_id}, _from, state) do
    state = revoke_character_session(state, character_id)
    session_id = random_session_id()
    now = System.system_time(:second)

    claims = %{
      "user_id" => user_id,
      "character_id" => character_id,
      "protocol_version" => @protocol_version,
      "session_id" => session_id,
      "issued_at" => now
    }

    session = %{
      claims: claims,
      character_id: character_id,
      expires_at: now + @max_age,
      last_sequence: 0
    }

    SessionRegistry.supersede(character_id, session_id)

    next_state = %{
      state
      | sessions: Map.put(state.sessions, session_id, session),
        by_character: Map.put(state.by_character, character_id, session_id)
    }

    {:reply, claims, next_state}
  end

  def handle_call({:validate, claims}, _from, state) do
    reply =
      with %{
             "session_id" => session_id,
             "character_id" => character_id,
             "protocol_version" => @protocol_version
           } <- claims,
           %{claims: stored_claims, character_id: ^character_id, expires_at: expires_at} <-
             Map.get(state.sessions, session_id),
           true <- stored_claims == claims,
           true <- expires_at > System.system_time(:second),
           ^session_id <- Map.get(state.by_character, character_id) do
        :ok
      else
        _ -> {:error, :inactive_game_session}
      end

    {:reply, reply, state}
  end

  def handle_call({:accept_sequence, session_id, sequence}, _from, state) do
    case Map.get(state.sessions, session_id) do
      %{last_sequence: previous} = session when sequence > previous ->
        next_session = %{session | last_sequence: sequence}
        {:reply, :ok, put_in(state, [:sessions, session_id], next_session)}

      %{last_sequence: _previous} ->
        {:reply, {:error, :duplicate_command}, state}

      nil ->
        {:reply, {:error, :inactive_game_session}, state}
    end
  end

  def handle_call({:last_sequence, session_id}, _from, state) do
    sequence =
      case Map.get(state.sessions, session_id) do
        %{last_sequence: last_sequence} -> last_sequence
        nil -> 0
      end

    {:reply, sequence, state}
  end

  def handle_call({:revoke, session_id}, _from, state) do
    {:reply, :ok, revoke_session(state, session_id)}
  end

  @impl true
  def handle_info(:cleanup, state) do
    now = System.system_time(:second)

    next_state =
      Enum.reduce(state.sessions, state, fn
        {session_id, %{expires_at: expires_at}}, acc when expires_at <= now ->
          revoke_session(acc, session_id)

        _session, acc ->
          acc
      end)

    schedule_cleanup()
    {:noreply, next_state}
  end

  defp revoke_character_session(state, character_id) do
    case Map.get(state.by_character, character_id) do
      nil -> state
      session_id -> revoke_session(state, session_id)
    end
  end

  defp revoke_session(state, session_id) do
    case Map.pop(state.sessions, session_id) do
      {nil, _sessions} ->
        state

      {%{character_id: character_id}, sessions} ->
        %{
          state
          | sessions: sessions,
            by_character: Map.delete(state.by_character, character_id)
        }
    end
  end

  defp random_session_id do
    24
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end

  defp schedule_cleanup do
    Process.send_after(self(), :cleanup, @cleanup_interval)
  end
end
