defmodule Grimmorts.NativeLoginRateLimiter do
  @moduledoc """
  Applies a small node-local fixed-window limit before native password hashing.

  Attempts are counted independently by remote IP and by a SHA-256 fingerprint
  of the trimmed, case-normalized email. Raw email addresses are never retained
  in limiter state. The limiter is deliberately disposable; durable account
  and session state remains in PostgreSQL.
  """

  use GenServer

  @default_window_ms 60_000
  @default_ip_limit 30
  @default_email_limit 10

  @type remote_ip :: :inet.ip_address() | term()

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @spec check_and_record(remote_ip(), String.t()) ::
          :ok | {:error, {:rate_limited, pos_integer()}}
  def check_and_record(remote_ip, email) when is_binary(email) do
    check_at(__MODULE__, remote_ip, email, now_ms())
  end

  @doc false
  def check_at(server, remote_ip, email, now)
      when is_binary(email) and is_integer(now) do
    GenServer.call(server, {:check_and_record, remote_ip, email, now})
  end

  @doc false
  def reset(server \\ __MODULE__), do: GenServer.call(server, :reset)

  @doc false
  def limits(server \\ __MODULE__), do: GenServer.call(server, :limits)

  @impl true
  def init(opts) do
    configured = Application.get_env(:grimmorts, __MODULE__, [])

    config = %{
      window_ms:
        positive_integer(
          Keyword.get(opts, :window_ms, Keyword.get(configured, :window_ms, @default_window_ms)),
          :window_ms
        ),
      ip_limit:
        positive_integer(
          Keyword.get(opts, :ip_limit, Keyword.get(configured, :ip_limit, @default_ip_limit)),
          :ip_limit
        ),
      email_limit:
        positive_integer(
          Keyword.get(
            opts,
            :email_limit,
            Keyword.get(configured, :email_limit, @default_email_limit)
          ),
          :email_limit
        )
    }

    cleanup_interval_ms =
      positive_integer(
        Keyword.get(opts, :cleanup_interval_ms, config.window_ms),
        :cleanup_interval_ms
      )

    schedule_cleanup(cleanup_interval_ms)

    {:ok,
     %{
       buckets: %{},
       config: config,
       cleanup_interval_ms: cleanup_interval_ms
     }}
  end

  @impl true
  def handle_call({:check_and_record, remote_ip, email, now}, _from, state) do
    keys = [
      {{:ip, remote_ip}, state.config.ip_limit},
      {{:email, email_fingerprint(email)}, state.config.email_limit}
    ]

    {entries, buckets} =
      Enum.map_reduce(keys, state.buckets, fn {key, limit}, buckets ->
        entry = active_entry(Map.get(buckets, key), now, state.config.window_ms)
        {{key, limit, entry}, Map.put(buckets, key, entry)}
      end)

    blocked =
      Enum.filter(entries, fn {_key, limit, entry} ->
        entry.count >= limit
      end)

    case blocked do
      [] ->
        buckets =
          Enum.reduce(entries, buckets, fn {key, _limit, entry}, acc ->
            Map.put(acc, key, %{entry | count: entry.count + 1})
          end)

        {:reply, :ok, %{state | buckets: buckets}}

      blocked ->
        retry_after =
          blocked
          |> Enum.map(fn {_key, _limit, entry} ->
            retry_after_seconds(entry, now, state.config.window_ms)
          end)
          |> Enum.max()

        {:reply, {:error, {:rate_limited, retry_after}}, %{state | buckets: buckets}}
    end
  end

  def handle_call(:reset, _from, state) do
    {:reply, :ok, %{state | buckets: %{}}}
  end

  def handle_call(:limits, _from, state) do
    {:reply, state.config, state}
  end

  @impl true
  def handle_info(:cleanup, state) do
    now = now_ms()

    buckets =
      Map.reject(state.buckets, fn {_key, entry} ->
        expired?(entry, now, state.config.window_ms)
      end)

    schedule_cleanup(state.cleanup_interval_ms)
    {:noreply, %{state | buckets: buckets}}
  end

  defp active_entry(nil, now, _window_ms), do: %{count: 0, started_at: now}

  defp active_entry(entry, now, window_ms) do
    if expired?(entry, now, window_ms),
      do: %{count: 0, started_at: now},
      else: entry
  end

  defp expired?(entry, now, window_ms) do
    now - entry.started_at >= window_ms
  end

  defp retry_after_seconds(entry, now, window_ms) do
    remaining_ms = max(entry.started_at + window_ms - now, 1)
    max(div(remaining_ms + 999, 1_000), 1)
  end

  defp email_fingerprint(email) do
    normalized_email =
      email
      |> String.trim()
      |> String.downcase()

    :crypto.hash(:sha256, normalized_email)
  end

  defp positive_integer(value, _name) when is_integer(value) and value > 0, do: value

  defp positive_integer(value, name) do
    raise ArgumentError, "#{name} must be a positive integer, got: #{inspect(value)}"
  end

  defp schedule_cleanup(interval_ms) do
    Process.send_after(self(), :cleanup, interval_ms)
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
