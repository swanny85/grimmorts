defmodule Grimmorts.World.Leases do
  @moduledoc """
  PostgreSQL-backed zone ownership leases with fencing generations.

  A stale owner cannot renew or release a newer owner's lease because both the
  owner node and generation must match.
  """

  import Ecto.Query

  alias Grimmorts.Repo
  alias Grimmorts.World.ZoneLease

  @lease_seconds 10

  @spec acquire(String.t(), String.t()) ::
          {:ok, ZoneLease.t()} | {:error, :owned | Ecto.Changeset.t()}
  def acquire(instance_id, owner_node) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [instance_id])
      now = DateTime.utc_now(:microsecond)
      expires_at = DateTime.add(now, @lease_seconds, :second)

      case Repo.one(
             from lease in ZoneLease,
               where: lease.instance_id == ^instance_id,
               lock: "FOR UPDATE"
           ) do
        nil ->
          changeset =
            ZoneLease.changeset(%ZoneLease{}, %{
              instance_id: instance_id,
              owner_node: owner_node,
              generation: 1,
              lease_expires_at: expires_at
            })

          case Repo.insert(changeset) do
            {:ok, lease} -> {:ok, lease}
            {:error, changeset} -> {:error, changeset}
          end

        %ZoneLease{} = lease ->
          expired? = DateTime.compare(lease.lease_expires_at, now) in [:lt, :eq]

          if expired? or lease.owner_node == owner_node do
            generation =
              if lease.owner_node == owner_node, do: lease.generation, else: lease.generation + 1

            changeset =
              ZoneLease.changeset(lease, %{
                owner_node: owner_node,
                generation: generation,
                lease_expires_at: expires_at
              })

            case Repo.update(changeset) do
              {:ok, lease} -> {:ok, lease}
              {:error, changeset} -> {:error, changeset}
            end
          else
            {:error, :owned}
          end
      end
    end)
  end

  @spec renew(String.t(), String.t(), pos_integer()) :: :ok | {:error, :stale_owner}
  def renew(instance_id, owner_node, generation) do
    expires_at = DateTime.add(DateTime.utc_now(:microsecond), @lease_seconds, :second)

    {updated, _rows} =
      from(lease in ZoneLease,
        where:
          lease.instance_id == ^instance_id and
            lease.owner_node == ^owner_node and
            lease.generation == ^generation
      )
      |> Repo.update_all(
        set: [lease_expires_at: expires_at, updated_at: DateTime.utc_now(:microsecond)]
      )

    if updated == 1, do: :ok, else: {:error, :stale_owner}
  end

  @spec release(String.t(), String.t(), pos_integer()) :: :ok | {:error, :stale_owner}
  def release(instance_id, owner_node, generation) do
    {deleted, _rows} =
      from(lease in ZoneLease,
        where:
          lease.instance_id == ^instance_id and
            lease.owner_node == ^owner_node and
            lease.generation == ^generation
      )
      |> Repo.delete_all()

    if deleted == 1, do: :ok, else: {:error, :stale_owner}
  end
end
