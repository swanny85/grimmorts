defmodule Grimmorts.Simulation.State do
  @moduledoc """
  Immutable state advanced by `Grimmorts.Simulation.step/1`.
  """

  alias Grimmorts.Simulation.Entity

  @enforce_keys [:zone_id, :instance_id, :content_version, :bounds, :spawn]
  defstruct [
    :zone_id,
    :instance_id,
    :content_version,
    :bounds,
    :spawn,
    :bind_shrine,
    tick: 0,
    entities: %{},
    anchors: %{},
    obstacles: [],
    discoverable_areas: [],
    commands: [],
    events: [],
    last_client_sequences: %{},
    next_network_id: 10_000,
    rng_state: 7_919
  ]

  @type t :: %__MODULE__{
          zone_id: String.t(),
          instance_id: String.t(),
          content_version: String.t(),
          bounds: map(),
          spawn: Entity.position(),
          bind_shrine: Entity.position() | nil,
          tick: non_neg_integer(),
          entities: %{optional(non_neg_integer()) => Entity.t()},
          anchors: %{optional(String.t()) => Entity.position()},
          obstacles: [map()],
          discoverable_areas: [map()],
          commands: list(),
          events: [map()],
          last_client_sequences: %{optional(non_neg_integer()) => non_neg_integer()},
          next_network_id: non_neg_integer(),
          rng_state: non_neg_integer()
        }
end
