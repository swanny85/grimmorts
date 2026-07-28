defmodule Grimmorts.Groups.RecruiterCatalog do
  @moduledoc """
  Server-owned hireling definitions and recruiter qualification.

  Contract prices, roles, classes, and display names are deliberately sourced
  here rather than accepted from a browser request.
  """

  alias Grimmorts.Content

  @billing_period_seconds 10 * 60
  @recruiter_radius 2_500

  @class_roles %{
    "vanguard" => "tank",
    "cleric" => "healer",
    "rogue" => "melee_dps",
    "ranger" => "ranged_dps",
    "wizard" => "ranged_dps",
    "druid" => "support",
    "enchanter" => "crowd_control"
  }

  @offerings [
    %{
      id: "ironbound_sentinel",
      name: "Mara Venn",
      class_key: "vanguard",
      role_key: "tank",
      periodic_fee: 36,
      summary: "A disciplined shield-bearer who holds threat and protects the line."
    },
    %{
      id: "dawn_mender",
      name: "Brother Caldus",
      class_key: "cleric",
      role_key: "healer",
      periodic_fee: 42,
      summary: "A steady field healer trained to mend wounds and restore fallen allies."
    },
    %{
      id: "gloam_knife",
      name: "Sable Rook",
      class_key: "rogue",
      role_key: "melee_dps",
      periodic_fee: 34,
      summary: "A close-range striker who exploits distracted enemies."
    },
    %{
      id: "trail_sentinel",
      name: "Orin Thatch",
      class_key: "ranger",
      role_key: "ranged_dps",
      periodic_fee: 38,
      summary: "A patient archer who assists the party from a safe distance."
    },
    %{
      id: "ember_savant",
      name: "Ilyra Quill",
      class_key: "wizard",
      role_key: "ranged_dps",
      periodic_fee: 44,
      summary: "A volatile spellcaster focused on ranged magical damage."
    },
    %{
      id: "briar_warden",
      name: "Fen Alder",
      class_key: "druid",
      role_key: "support",
      periodic_fee: 40,
      summary: "A flexible guide who supplements healing and battlefield control."
    },
    %{
      id: "veil_speaker",
      name: "Nemea Vale",
      class_key: "enchanter",
      role_key: "crowd_control",
      periodic_fee: 46,
      summary: "A tactician who lulls social enemies and controls dangerous pulls."
    }
  ]

  @spec list() :: [map()]
  def list, do: @offerings

  @spec fetch(String.t()) :: {:ok, map()} | {:error, :hireling_not_found}
  def fetch(id) when is_binary(id) do
    case Enum.find(@offerings, &(&1.id == id)) do
      nil -> {:error, :hireling_not_found}
      offering -> {:ok, offering}
    end
  end

  def fetch(_id), do: {:error, :hireling_not_found}

  @spec billing_period_seconds() :: pos_integer()
  def billing_period_seconds, do: @billing_period_seconds

  @spec role_for_class(String.t()) :: String.t() | nil
  def role_for_class(class_key) when is_binary(class_key), do: Map.get(@class_roles, class_key)
  def role_for_class(_class_key), do: nil

  @spec recruiter() :: map()
  def recruiter do
    zone = Content.fetch!("zone", "gloamreach")
    recruiter = Content.fetch!("npcs", "briarwatch_recruiter")
    spawn = zone["spawn"]

    %{
      id: "lanternwatch_recruiter",
      name: recruiter["name"],
      zone_key: zone["id"],
      position: %{x: spawn["x"], z: spawn["z"]},
      radius: @recruiter_radius
    }
  end

  @spec qualify(map()) :: :ok | {:error, atom()}
  def qualify(%{zone_key: zone_key, x: x, z: z})
      when is_binary(zone_key) and is_integer(x) and is_integer(z) do
    recruiter = recruiter()

    cond do
      zone_key != recruiter.zone_key ->
        {:error, :recruiter_wrong_zone}

      squared_distance(%{x: x, z: z}, recruiter.position) >
          recruiter.radius * recruiter.radius ->
        {:error, :recruiter_too_far}

      true ->
        :ok
    end
  end

  def qualify(_location), do: {:error, :recruiter_location_unavailable}

  defp squared_distance(left, right) do
    dx = left.x - right.x
    dz = left.z - right.z
    dx * dx + dz * dz
  end
end
