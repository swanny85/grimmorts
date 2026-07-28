defmodule Grimmorts.Simulation.Geometry do
  @moduledoc """
  Integer-friendly visibility checks shared by camp aggro and combat.

  Obstacles are axis-aligned rectangles expressed in authoritative centimetres:
  `%{min_x: ..., max_x: ..., min_z: ..., max_z: ...}`.
  """

  @type point :: %{required(:x) => integer(), required(:z) => integer()}
  @type obstacle :: %{
          required(:min_x) => integer(),
          required(:max_x) => integer(),
          required(:min_z) => integer(),
          required(:max_z) => integer()
        }

  @spec line_of_sight?(point(), point(), [obstacle()]) :: boolean()
  def line_of_sight?(from, to, obstacles) do
    Enum.all?(obstacles, &(not segment_intersects_rectangle?(from, to, &1)))
  end

  @doc """
  Returns whether a point is outside every configured walkability obstacle.

  Rectangle boundaries are intentionally blocked so authoritative movement
  never rests on, or leaks through, a collision edge.
  """
  @spec walkable_point?(point(), [obstacle()]) :: boolean()
  def walkable_point?(point, obstacles) do
    Enum.all?(obstacles, &(not point_inside?(point, &1)))
  end

  @doc """
  Returns whether the complete segment is clear of walkability obstacles.
  """
  @spec walkable_segment?(point(), point(), [obstacle()]) :: boolean()
  def walkable_segment?(from, to, obstacles), do: line_of_sight?(from, to, obstacles)

  defp segment_intersects_rectangle?(from, to, obstacle) do
    point_inside?(from, obstacle) or
      point_inside?(to, obstacle) or
      Enum.any?(edges(obstacle), fn {edge_start, edge_end} ->
        segments_intersect?(from, to, edge_start, edge_end)
      end)
  end

  defp point_inside?(point, obstacle) do
    point.x >= obstacle.min_x and point.x <= obstacle.max_x and
      point.z >= obstacle.min_z and point.z <= obstacle.max_z
  end

  defp edges(obstacle) do
    north_west = %{x: obstacle.min_x, z: obstacle.min_z}
    north_east = %{x: obstacle.max_x, z: obstacle.min_z}
    south_east = %{x: obstacle.max_x, z: obstacle.max_z}
    south_west = %{x: obstacle.min_x, z: obstacle.max_z}

    [
      {north_west, north_east},
      {north_east, south_east},
      {south_east, south_west},
      {south_west, north_west}
    ]
  end

  defp segments_intersect?(a, b, c, d) do
    first = orientation(a, b, c)
    second = orientation(a, b, d)
    third = orientation(c, d, a)
    fourth = orientation(c, d, b)

    cond do
      first != second and third != fourth ->
        true

      first == 0 and on_segment?(a, c, b) ->
        true

      second == 0 and on_segment?(a, d, b) ->
        true

      third == 0 and on_segment?(c, a, d) ->
        true

      fourth == 0 and on_segment?(c, b, d) ->
        true

      true ->
        false
    end
  end

  defp orientation(a, b, c) do
    value = (b.z - a.z) * (c.x - b.x) - (b.x - a.x) * (c.z - b.z)

    cond do
      value == 0 -> 0
      value > 0 -> 1
      true -> 2
    end
  end

  defp on_segment?(a, point, b) do
    point.x <= max(a.x, b.x) and point.x >= min(a.x, b.x) and
      point.z <= max(a.z, b.z) and point.z >= min(a.z, b.z)
  end
end
