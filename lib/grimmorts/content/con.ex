defmodule Grimmorts.Content.Con do
  @moduledoc """
  Viewer-relative NPC difficulty colors used by nameplates and the minimap.
  Ultra-rare NPCs always use orange, regardless of level.
  """

  @spec color(integer(), integer(), boolean()) :: String.t()
  def color(_viewer_level, _npc_level, true), do: "orange"

  def color(viewer_level, npc_level, false)
      when is_integer(viewer_level) and is_integer(npc_level) do
    case npc_level - viewer_level do
      delta when delta <= -3 -> "green"
      -2 -> "light_blue"
      -1 -> "blue"
      delta when delta in 0..1 -> "yellow"
      2 -> "red"
      _ -> "purple"
    end
  end
end
