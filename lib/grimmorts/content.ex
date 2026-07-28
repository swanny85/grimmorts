defmodule Grimmorts.Content do
  @moduledoc """
  Loads versioned, data-driven game content into a read-optimized ETS table.

  Content is addressed by stable string identifiers. Active zone processes pin a
  version and include it in their snapshots so clients can reject incompatible
  state rather than guessing.
  """

  use GenServer

  @table :grimmorts_content
  @default_version "v1"
  @kinds ~w(classes items npcs quests camps loot_tables zone)

  @type kind :: String.t()
  @type entry :: %{required(String.t()) => term()}

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec version() :: String.t()
  def version do
    lookup_meta(:version, @default_version)
  end

  @spec get(kind(), String.t()) :: {:ok, entry()} | :error
  def get(kind, id) when is_binary(kind) and is_binary(id) do
    case :ets.lookup(@table, {kind, id}) do
      [{{^kind, ^id}, entry}] -> {:ok, entry}
      [] -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @spec fetch!(kind(), String.t()) :: entry()
  def fetch!(kind, id) do
    case get(kind, id) do
      {:ok, entry} -> entry
      :error -> raise KeyError, key: {kind, id}, term: __MODULE__
    end
  end

  @spec list(kind()) :: [entry()]
  def list(kind) when is_binary(kind) do
    :ets.match_object(@table, {{kind, :_}, :_})
    |> Enum.map(fn {_key, entry} -> entry end)
    |> Enum.sort_by(&Map.get(&1, "id", ""))
  rescue
    ArgumentError -> []
  end

  @spec ability(String.t(), String.t()) :: {:ok, map()} | :error
  def ability(class_id, ability_id) do
    with {:ok, class} <- get("classes", class_id),
         ability when is_map(ability) <-
           Enum.find(class["abilities"], &(Map.get(&1, "id") == ability_id)) do
      {:ok, ability}
    else
      _ -> :error
    end
  end

  @spec reload() :: :ok | {:error, term()}
  def reload do
    GenServer.call(__MODULE__, :reload)
  end

  @impl true
  def init(opts) do
    table =
      :ets.new(@table, [
        :named_table,
        :set,
        :public,
        read_concurrency: true
      ])

    version = Keyword.get(opts, :version, @default_version)

    with {:ok, schema} <- load_schema(),
         :ok <- load_version(table, version, schema) do
      {:ok, %{table: table, version: version, schema: schema}}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call(:reload, _from, state) do
    case load_version(state.table, state.version, state.schema) do
      :ok -> {:reply, :ok, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp load_schema do
    path = Application.app_dir(:grimmorts, "priv/game_content/schema/content.schema.json")

    try do
      with {:ok, bytes} <- File.read(path),
           {:ok, document} <- Jason.decode(bytes) do
        {:ok, ExJsonSchema.Schema.resolve(document)}
      else
        {:error, reason} -> {:error, {path, reason}}
      end
    rescue
      error -> {:error, {path, error}}
    end
  end

  defp load_version(table, version, schema) do
    base = Application.app_dir(:grimmorts, "priv/game_content/#{version}")

    case read_version(base, version, schema) do
      {:ok, records} ->
        :ets.delete_all_objects(table)
        :ets.insert(table, records)
        :ets.insert(table, {{:meta, :version}, version})
        :ok

      error ->
        error
    end
  end

  defp read_version(base, version, schema) do
    @kinds
    |> Enum.reduce_while({:ok, []}, fn kind, {:ok, records} ->
      path = Path.join(base, "#{kind}.json")

      with {:ok, bytes} <- File.read(path),
           {:ok, document} <- Jason.decode(bytes),
           :ok <- validate_document(schema, document, version, kind) do
        entries = Enum.map(document["entries"], &{{kind, &1["id"]}, &1})
        {:cont, {:ok, entries ++ records}}
      else
        {:error, reason} -> {:halt, {:error, {path, reason}}}
      end
    end)
  end

  defp validate_document(
         schema,
         %{"version" => version, "kind" => kind, "entries" => entries} = document,
         version,
         kind
       )
       when is_list(entries) do
    ids = Enum.map(entries, &Map.get(&1, "id"))

    with :ok <- ExJsonSchema.Validator.validate(schema, document),
         true <- MapSet.size(MapSet.new(ids)) == length(ids) do
      :ok
    else
      {:error, errors} -> {:error, {:schema, errors}}
      false -> {:error, :duplicate_identifiers}
    end
  end

  defp validate_document(_schema, _document, _version, _kind), do: {:error, :invalid_document}

  defp lookup_meta(key, default) do
    case :ets.lookup(@table, {:meta, key}) do
      [{{:meta, ^key}, value}] -> value
      [] -> default
    end
  rescue
    ArgumentError -> default
  end
end
