defmodule Grimmorts.World.Manager do
  @moduledoc """
  Assigns parties to public overflow instances while keeping each party intact.
  """

  use GenServer

  alias Grimmorts.World.ZoneServer
  alias Grimmorts.World.ZoneSupervisor

  @soft_capacity 54

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec assign_instance(String.t() | nil) :: {:ok, String.t()} | {:error, term()}
  def assign_instance(party_id \\ nil) do
    GenServer.call(__MODULE__, {:assign, party_id})
  end

  @spec instances() :: [String.t()]
  def instances, do: GenServer.call(__MODULE__, :instances)

  @spec instance_for_party(String.t()) :: {:ok, String.t()} | :error
  def instance_for_party(party_id) when is_binary(party_id) do
    GenServer.call(__MODULE__, {:instance_for_party, party_id})
  end

  @spec remember_party_instance(String.t(), String.t()) :: :ok | {:error, :unknown_instance}
  def remember_party_instance(party_id, instance_id)
      when is_binary(party_id) and is_binary(instance_id) do
    GenServer.call(__MODULE__, {:remember_party_instance, party_id, instance_id})
  end

  @impl true
  def init(_opts) do
    {:ok, %{instances: [], party_assignments: %{}, next_number: 1}, {:continue, :start_default}}
  end

  @impl true
  def handle_continue(:start_default, state) do
    case start_instance(state) do
      {:ok, _instance_id, next_state} -> {:noreply, next_state}
      {:error, _reason} -> {:noreply, state}
    end
  end

  @impl true
  def handle_call({:assign, party_id}, _from, state) do
    case party_id && Map.get(state.party_assignments, party_id) do
      instance_id when is_binary(instance_id) ->
        {:reply, {:ok, instance_id}, state}

      _ ->
        assign_open_instance(state, party_id)
    end
  end

  def handle_call(:instances, _from, state) do
    {:reply, state.instances, state}
  end

  def handle_call({:instance_for_party, party_id}, _from, state) do
    case Map.fetch(state.party_assignments, party_id) do
      {:ok, instance_id} -> {:reply, {:ok, instance_id}, state}
      :error -> {:reply, :error, state}
    end
  end

  def handle_call({:remember_party_instance, party_id, instance_id}, _from, state) do
    if instance_id in state.instances do
      {:reply, :ok, remember_party(state, party_id, instance_id)}
    else
      {:reply, {:error, :unknown_instance}, state}
    end
  end

  defp assign_open_instance(state, party_id) do
    instance_id =
      Enum.find(state.instances, fn id ->
        safe_player_count(id) < @soft_capacity
      end)

    case instance_id do
      nil ->
        case start_instance(state) do
          {:ok, new_id, next_state} ->
            {:reply, {:ok, new_id}, remember_party(next_state, party_id, new_id)}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end

      id ->
        {:reply, {:ok, id}, remember_party(state, party_id, id)}
    end
  end

  defp start_instance(state) do
    instance_id = "gloamreach-#{state.next_number}"
    child = {ZoneServer, instance_id: instance_id}

    case DynamicSupervisor.start_child(ZoneSupervisor, child) do
      {:ok, _pid} ->
        {:ok, instance_id,
         %{
           state
           | instances: state.instances ++ [instance_id],
             next_number: state.next_number + 1
         }}

      {:error, {:already_started, _pid}} ->
        {:ok, instance_id, state}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp remember_party(state, nil, _instance_id), do: state

  defp remember_party(state, party_id, instance_id) do
    %{state | party_assignments: Map.put(state.party_assignments, party_id, instance_id)}
  end

  defp safe_player_count(instance_id) do
    ZoneServer.player_count(instance_id)
  catch
    :exit, _reason -> @soft_capacity
  end
end
