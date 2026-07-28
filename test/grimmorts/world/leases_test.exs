defmodule Grimmorts.World.LeasesTest do
  use Grimmorts.DataCase, async: false

  alias Grimmorts.Repo
  alias Grimmorts.World.{Leases, ZoneLease}

  test "an expired lease increments its fence and rejects the stale owner" do
    instance_id = "lease-test-" <> Ecto.UUID.generate()

    assert {:ok, first} = Leases.acquire(instance_id, "beam-a")
    assert first.generation == 1

    first
    |> Ecto.Changeset.change(
      lease_expires_at: DateTime.add(DateTime.utc_now(:microsecond), -1, :second)
    )
    |> Repo.update!()

    assert {:ok, replacement} = Leases.acquire(instance_id, "beam-b")
    assert replacement.generation == 2

    assert {:error, :stale_owner} =
             Leases.renew(instance_id, "beam-a", first.generation)

    assert {:error, :stale_owner} =
             Leases.release(instance_id, "beam-a", first.generation)

    assert :ok = Leases.renew(instance_id, "beam-b", replacement.generation)
    assert :ok = Leases.release(instance_id, "beam-b", replacement.generation)
    refute Repo.get_by(ZoneLease, instance_id: instance_id)
  end
end
