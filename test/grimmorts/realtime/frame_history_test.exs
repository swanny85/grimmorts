defmodule Grimmorts.Realtime.FrameHistoryTest do
  use ExUnit.Case, async: false

  alias Grimmorts.Realtime.FrameHistory

  test "returns recent frames and reports a miss outside the reconnect window" do
    instance_id = "history-" <> Ecto.UUID.generate()

    FrameHistory.record(%{instance_id: instance_id, server_tick: 10, entities: []})
    FrameHistory.record(%{instance_id: instance_id, server_tick: 12, entities: []})

    assert {:ok, [%{server_tick: 12}]} = FrameHistory.since(instance_id, 10)
    assert :miss = FrameHistory.since(instance_id, 1)
    assert FrameHistory.latest_tick(instance_id) == 12
  end
end
