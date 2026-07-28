defmodule Grimmorts.World.NavigationTest do
  use ExUnit.Case, async: true

  alias Grimmorts.Simulation.Geometry
  alias Grimmorts.World.Navigation
  alias Grimmorts.World.StarterZone

  test "keeps local moves direct" do
    assert Navigation.path(%{x: 0, z: 29_200}, %{x: 120, z: 28_900}) == [
             %{x: 120, z: 28_900}
           ]
  end

  test "routes long travel through the baked corridor and preserves destination" do
    destination = %{x: 12_100, z: 44_800}
    path = Navigation.path(%{x: 0, z: 29_200}, destination)

    assert length(path) > 3
    assert List.last(path) == destination
  end

  test "repairs canonical segments around both ruin walls deterministically" do
    state = StarterZone.build("navigation-walls")

    for {from, destination} <- [
          {%{x: 10_800, z: 44_800}, %{x: 12_100, z: 44_800}},
          {%{x: 12_100, z: 44_800}, %{x: 13_500, z: 44_800}},
          {%{x: 10_800, z: 44_800}, %{x: 13_500, z: 44_800}}
        ] do
      refute Geometry.walkable_segment?(from, destination, state.obstacles)

      assert {:ok, first_path} =
               Navigation.path(from, destination, state.obstacles, state.bounds)

      assert {:ok, second_path} =
               Navigation.path(from, destination, state.obstacles, state.bounds)

      assert first_path == second_path
      assert length(first_path) > 1
      assert List.last(first_path) == destination
      assert_walkable_path(from, first_path, state)
    end
  end

  test "rejects obstacle-contained and off-map endpoints" do
    state = StarterZone.build("navigation-invalid")
    start = %{x: 10_800, z: 44_800}

    assert {:error, :unwalkable_destination} =
             Navigation.path(
               start,
               %{x: 11_300, z: 44_800},
               state.obstacles,
               state.bounds
             )

    assert {:error, :outside_bounds} =
             Navigation.path(
               start,
               %{x: state.bounds.max_x + 1, z: 44_800},
               state.obstacles,
               state.bounds
             )
  end

  defp assert_walkable_path(from, path, state) do
    [from | path]
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(fn [left, right] ->
      assert Geometry.walkable_point?(right, state.obstacles)
      assert Geometry.walkable_segment?(left, right, state.obstacles)
    end)
  end
end
