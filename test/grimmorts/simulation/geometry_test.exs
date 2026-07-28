defmodule Grimmorts.Simulation.GeometryTest do
  use ExUnit.Case, async: true

  alias Grimmorts.Simulation.Geometry

  test "axis-aligned ruin walls block crossing sight lines but not nearby clear lines" do
    wall = %{min_x: 100, max_x: 200, min_z: -50, max_z: 50}

    refute Geometry.line_of_sight?(%{x: 0, z: 0}, %{x: 300, z: 0}, [wall])
    assert Geometry.line_of_sight?(%{x: 0, z: 100}, %{x: 300, z: 100}, [wall])
  end
end
