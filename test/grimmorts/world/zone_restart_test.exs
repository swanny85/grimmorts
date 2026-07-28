defmodule Grimmorts.World.ZoneRestartTest do
  use Grimmorts.DataCase, async: false

  alias Grimmorts.World.{ZoneServer, ZoneSupervisor}

  test "the dynamic supervisor replaces a killed zone instance" do
    instance_id = "restart-test-" <> Ecto.UUID.generate()

    assert {:ok, first_pid} =
             DynamicSupervisor.start_child(
               ZoneSupervisor,
               {ZoneServer, instance_id: instance_id}
             )

    first_reference = Process.monitor(first_pid)
    Process.exit(first_pid, :kill)
    assert_receive {:DOWN, ^first_reference, :process, ^first_pid, :killed}

    replacement_pid = eventually_registered_pid(instance_id, first_pid)
    assert is_pid(replacement_pid)
    assert replacement_pid != first_pid
    assert Process.alive?(replacement_pid)

    snapshot = ZoneServer.snapshot(instance_id)
    assert snapshot.instance_id == instance_id
    assert snapshot.server_tick >= 0

    on_exit(fn ->
      if Process.alive?(replacement_pid) do
        DynamicSupervisor.terminate_child(ZoneSupervisor, replacement_pid)
      end
    end)
  end

  defp eventually_registered_pid(instance_id, rejected_pid, attempts \\ 50)

  defp eventually_registered_pid(_instance_id, _rejected_pid, 0), do: nil

  defp eventually_registered_pid(instance_id, rejected_pid, attempts) do
    case Registry.lookup(Grimmorts.World.ZoneRegistry, instance_id) do
      [{pid, _value}]
      when is_pid(pid) and pid != rejected_pid ->
        pid

      _not_replaced ->
        Process.sleep(10)
        eventually_registered_pid(instance_id, rejected_pid, attempts - 1)
    end
  end
end
