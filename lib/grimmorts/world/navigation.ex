defmodule Grimmorts.World.Navigation do
  @moduledoc """
  Authoritative navigation over the baked starter-zone waypoint graph.

  The graph represents broad walkable corridors exported alongside the visual
  zone. Long travel uses A* and a small funnel pass to remove collinear
  portals. Authoritative callers additionally provide zone bounds and obstacle
  rectangles; unsafe corridor segments are repaired through a deterministic
  visibility graph around those rectangles.
  """

  alias Grimmorts.Simulation.Geometry

  @obstacle_clearance 25

  @nodes %{
    lanternwatch: %{x: 0, z: 29_200},
    south_gate: %{x: -200, z: 29_300},
    lantern_road: %{x: 2_500, z: 31_700},
    moss_bridge: %{x: 4_800, z: 34_600},
    crossroads: %{x: 6_500, z: 37_600},
    west_thicket: %{x: 4_000, z: 37_500},
    road_bend: %{x: 7_700, z: 40_400},
    hollow_approach: %{x: 8_600, z: 41_700},
    ashen_hollow: %{x: 8_600, z: 41_800},
    ruined_watch: %{x: 12_100, z: 44_800},
    southern_ruins: %{x: 15_000, z: 48_000}
  }

  @edges %{
    lanternwatch: [:south_gate],
    south_gate: [:lanternwatch, :lantern_road],
    lantern_road: [:south_gate, :moss_bridge],
    moss_bridge: [:lantern_road, :crossroads],
    crossroads: [:moss_bridge, :west_thicket, :road_bend],
    west_thicket: [:crossroads, :hollow_approach],
    road_bend: [:crossroads, :hollow_approach, :ruined_watch],
    hollow_approach: [:west_thicket, :road_bend, :ashen_hollow],
    ashen_hollow: [:hollow_approach, :ruined_watch],
    ruined_watch: [:road_bend, :ashen_hollow, :southern_ruins],
    southern_ruins: [:ruined_watch]
  }

  @type bounds :: %{
          required(:min_x) => integer(),
          required(:max_x) => integer(),
          required(:min_z) => integer(),
          required(:max_z) => integer()
        }

  @doc """
  Returns the baked corridor without collision repair.

  Authoritative simulation code must use `path/4`, which validates bounds and
  obstacle clearance.
  """
  @spec path(Geometry.point(), Geometry.point()) :: [Geometry.point()]
  def path(start_position, destination) do
    canonical_path(start_position, destination)
  end

  @doc """
  Builds an authoritative obstacle-safe path.

  The baked waypoint route remains the high-level travel boundary. Each segment
  is then either accepted directly or routed around configured obstacle corners.
  """
  @spec path(
          Geometry.point(),
          Geometry.point(),
          [Geometry.obstacle()],
          bounds()
        ) :: {:ok, [Geometry.point()]} | {:error, atom()}
  def path(start_position, destination, obstacles, bounds) do
    with :ok <- validate_position(start_position, obstacles, bounds, :unwalkable_start),
         :ok <-
           validate_position(destination, obstacles, bounds, :unwalkable_destination),
         {:ok, routed} <-
           route_segments(
             [start_position | canonical_path(start_position, destination)],
             obstacles,
             bounds
           ) do
      {:ok, deduplicate_adjacent(routed)}
    end
  end

  defp canonical_path(start_position, destination) do
    if distance(start_position, destination) <= 4_000 do
      [destination]
    else
      start_node = nearest_node(start_position)
      goal_node = nearest_node(destination)

      start_node
      |> a_star(goal_node)
      |> Enum.map(&Map.fetch!(@nodes, &1))
      |> Kernel.++([destination])
      |> funnel()
    end
  end

  @spec funnel([map()]) :: [map()]
  def funnel([first, second | rest]) do
    Enum.reduce(rest, [second, first], fn point, [previous, before_previous | tail] = acc ->
      if collinear?(before_previous, previous, point) do
        [point, before_previous | tail]
      else
        [point | acc]
      end
    end)
    |> Enum.reverse()
  end

  def funnel(points), do: points

  defp route_segments(points, obstacles, bounds) do
    points
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.reduce_while({:ok, []}, fn [from, to], {:ok, routed} ->
      case route_segment(from, to, obstacles, bounds) do
        {:ok, segment} -> {:cont, {:ok, routed ++ segment}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp route_segment(from, to, _obstacles, _bounds) when from == to, do: {:ok, []}

  defp route_segment(from, to, obstacles, bounds) do
    cond do
      not valid_route_point?(from, obstacles, bounds) ->
        {:error, :path_blocked}

      not valid_route_point?(to, obstacles, bounds) ->
        {:error, :path_blocked}

      Geometry.walkable_segment?(from, to, obstacles) ->
        {:ok, [to]}

      true ->
        visibility_route(from, to, obstacles, bounds)
    end
  end

  defp visibility_route(from, to, obstacles, bounds) do
    points =
      obstacles
      |> Enum.flat_map(&clearance_corners/1)
      |> Kernel.++([from, to])
      |> Enum.filter(&valid_route_point?(&1, obstacles, bounds))
      |> Enum.uniq_by(&point_key/1)
      |> Enum.sort_by(&point_key/1)
      |> Map.new(&{point_key(&1), &1})

    start_key = point_key(from)
    goal_key = point_key(to)

    visibility_search(
      MapSet.new([start_key]),
      %{},
      %{start_key => 0.0},
      points,
      goal_key,
      obstacles
    )
    |> case do
      {:ok, keys} ->
        {:ok,
         keys
         |> Enum.drop(1)
         |> Enum.map(&Map.fetch!(points, &1))}

      :error ->
        {:error, :path_blocked}
    end
  end

  defp visibility_search(open, came_from, costs, points, goal, obstacles) do
    if MapSet.size(open) == 0 do
      :error
    else
      current =
        Enum.min_by(open, fn key ->
          {Map.fetch!(costs, key), key}
        end)

      if current == goal do
        {:ok, reconstruct_keys(came_from, current, [])}
      else
        current_point = Map.fetch!(points, current)

        neighbors =
          points
          |> Map.keys()
          |> Enum.reject(&(&1 == current))
          |> Enum.filter(fn key ->
            Geometry.walkable_segment?(
              current_point,
              Map.fetch!(points, key),
              obstacles
            )
          end)
          |> Enum.sort()

        {open, came_from, costs} =
          Enum.reduce(
            neighbors,
            {MapSet.delete(open, current), came_from, costs},
            fn neighbor, {open_acc, came_acc, cost_acc} ->
              tentative =
                Map.fetch!(cost_acc, current) +
                  distance(current_point, Map.fetch!(points, neighbor))

              if tentative < Map.get(cost_acc, neighbor, :infinity) do
                {
                  MapSet.put(open_acc, neighbor),
                  Map.put(came_acc, neighbor, current),
                  Map.put(cost_acc, neighbor, tentative)
                }
              else
                {open_acc, came_acc, cost_acc}
              end
            end
          )

        visibility_search(open, came_from, costs, points, goal, obstacles)
      end
    end
  end

  defp reconstruct_keys(came_from, current, path) do
    case Map.fetch(came_from, current) do
      {:ok, previous} -> reconstruct_keys(came_from, previous, [current | path])
      :error -> [current | path]
    end
  end

  defp clearance_corners(obstacle) do
    [
      %{
        x: obstacle.min_x - @obstacle_clearance,
        z: obstacle.min_z - @obstacle_clearance
      },
      %{
        x: obstacle.max_x + @obstacle_clearance,
        z: obstacle.min_z - @obstacle_clearance
      },
      %{
        x: obstacle.max_x + @obstacle_clearance,
        z: obstacle.max_z + @obstacle_clearance
      },
      %{
        x: obstacle.min_x - @obstacle_clearance,
        z: obstacle.max_z + @obstacle_clearance
      }
    ]
  end

  defp validate_position(position, obstacles, bounds, error) do
    cond do
      not in_bounds?(position, bounds) -> {:error, :outside_bounds}
      not Geometry.walkable_point?(position, obstacles) -> {:error, error}
      true -> :ok
    end
  end

  defp valid_route_point?(point, obstacles, bounds) do
    in_bounds?(point, bounds) and Geometry.walkable_point?(point, obstacles)
  end

  defp in_bounds?(point, bounds) do
    point.x >= bounds.min_x and point.x <= bounds.max_x and
      point.z >= bounds.min_z and point.z <= bounds.max_z
  end

  defp point_key(point), do: {point.x, point.z}

  defp deduplicate_adjacent(points) do
    points
    |> Enum.reduce([], fn point, acc ->
      case acc do
        [previous | _rest] when previous == point -> acc
        _ -> [point | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp a_star(start, goal) when start == goal, do: [start]

  defp a_star(start, goal) do
    search(MapSet.new([start]), %{}, %{start => 0.0}, %{start => heuristic(start, goal)}, goal)
  end

  defp search(open, came_from, costs, scores, goal) do
    if MapSet.size(open) == 0 do
      [goal]
    else
      current = Enum.min_by(open, &Map.get(scores, &1, :infinity))

      if current == goal do
        reconstruct(came_from, current, [])
      else
        open = MapSet.delete(open, current)

        {open, came_from, costs, scores} =
          Enum.reduce(Map.fetch!(@edges, current), {open, came_from, costs, scores}, fn neighbor,
                                                                                        {open_acc,
                                                                                         came_acc,
                                                                                         cost_acc,
                                                                                         score_acc} ->
            tentative = Map.fetch!(cost_acc, current) + edge_cost(current, neighbor)

            if tentative < Map.get(cost_acc, neighbor, :infinity) do
              {
                MapSet.put(open_acc, neighbor),
                Map.put(came_acc, neighbor, current),
                Map.put(cost_acc, neighbor, tentative),
                Map.put(score_acc, neighbor, tentative + heuristic(neighbor, goal))
              }
            else
              {open_acc, came_acc, cost_acc, score_acc}
            end
          end)

        search(open, came_from, costs, scores, goal)
      end
    end
  end

  defp reconstruct(came_from, current, path) do
    case Map.fetch(came_from, current) do
      {:ok, previous} -> reconstruct(came_from, previous, [current | path])
      :error -> [current | path]
    end
  end

  defp nearest_node(position) do
    @nodes
    |> Enum.min_by(fn {_name, node_position} -> distance(position, node_position) end)
    |> elem(0)
  end

  defp edge_cost(left, right), do: distance(Map.fetch!(@nodes, left), Map.fetch!(@nodes, right))
  defp heuristic(left, right), do: edge_cost(left, right)

  defp distance(left, right) do
    dx = left.x - right.x
    dz = left.z - right.z
    :math.sqrt(dx * dx + dz * dz)
  end

  defp collinear?(left, middle, right) do
    first_x = middle.x - left.x
    first_z = middle.z - left.z
    second_x = right.x - middle.x
    second_z = right.z - middle.z
    abs(first_x * second_z - first_z * second_x) < 100_000
  end
end
