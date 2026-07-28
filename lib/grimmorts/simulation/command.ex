defmodule Grimmorts.Simulation.Command do
  @moduledoc """
  A validated player intention queued for an authoritative simulation tick.
  """

  @types ~w(move_to stop select_target basic_attack cast_ability interact loot_decision hireling_order)a

  @enforce_keys [:actor_id, :type, :client_seq]
  defstruct [:actor_id, :type, :client_seq, :server_tick, payload: %{}]

  @type t :: %__MODULE__{
          actor_id: non_neg_integer(),
          type: atom(),
          client_seq: non_neg_integer(),
          server_tick: non_neg_integer() | nil,
          payload: map()
        }

  @spec new(map()) :: {:ok, t()} | {:error, atom()}
  def new(params) when is_map(params) do
    with {:ok, actor_id} <- integer_value(params, :actor_id),
         {:ok, client_seq} <- integer_value(params, :client_seq),
         {:ok, type} <- command_type(value(params, :type)) do
      {:ok,
       %__MODULE__{
         actor_id: actor_id,
         client_seq: client_seq,
         server_tick: optional_integer(params, :server_tick),
         type: type,
         payload: value(params, :payload) || %{}
       }}
    end
  end

  def new(_params), do: {:error, :invalid_command}

  defp command_type(type) when type in @types, do: {:ok, type}

  defp command_type(type) when is_binary(type) do
    Enum.find_value(@types, {:error, :unknown_command}, fn allowed ->
      if Atom.to_string(allowed) == type, do: {:ok, allowed}
    end)
  end

  defp command_type(_type), do: {:error, :unknown_command}

  defp integer_value(params, key) do
    case value(params, key) do
      value when is_integer(value) and value >= 0 -> {:ok, value}
      _ -> {:error, key}
    end
  end

  defp optional_integer(params, key) do
    case value(params, key) do
      value when is_integer(value) and value >= 0 -> value
      _ -> nil
    end
  end

  defp value(params, key) do
    Map.get(params, key) || Map.get(params, Atom.to_string(key))
  end
end
