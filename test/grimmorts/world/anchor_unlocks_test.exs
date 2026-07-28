defmodule Grimmorts.World.AnchorUnlocksTest do
  use Grimmorts.DataCase, async: false

  import Grimmorts.AccountsFixtures
  import Grimmorts.CharactersFixtures

  alias Grimmorts.Characters.Character
  alias Grimmorts.Outbox.Event

  alias Grimmorts.World.{
    AnchorUnlockReceipt,
    AnchorUnlocks,
    AnchorUnlockWorker,
    ZoneServer
  }

  test "persists an authoritative unlock and its outbox event exactly once" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    event = unlock_event(character.id)

    assert {:ok, :processed, result} =
             AnchorUnlocks.process_event("gloamreach-1", event)

    assert result.character_id == character.id
    assert result.anchor_id == "ashen_hollow"
    assert result.unlocked_anchors == ["ashen_hollow", "lanternwatch"]

    assert {:ok, :already_processed, replay} =
             AnchorUnlocks.process_event("gloamreach-1", event)

    assert replay.receipt.id == result.receipt.id
    assert replay.unlocked_anchors == result.unlocked_anchors
    assert Repo.get!(Character, character.id).unlocked_anchors == result.unlocked_anchors
    assert Repo.aggregate(AnchorUnlockReceipt, :count) == 1

    assert Repo.get_by!(
             Event,
             idempotency_key: "anchor_unlock:#{event.event_key}"
           ).event_type == "port_anchor.unlocked"
  end

  test "rejects forged, unknown, and malformed unlock events" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    original = unlock_event(character.id)

    assert {:error, :invalid_event} =
             AnchorUnlocks.process_event("gloamreach-1", %{
               original
               | event_key: "anchor-unlock:#{character.id}:lanternwatch"
             })

    assert {:error, :invalid_event} =
             AnchorUnlocks.process_event("gloamreach-1", %{
               original
               | anchor_id: "unknown_ring",
                 event_key: "anchor-unlock:#{character.id}:unknown_ring"
             })

    assert {:error, :invalid_event} =
             AnchorUnlocks.process_event("gloamreach-1", %{
               original
               | character_id: "not-a-uuid",
                 event_key: "anchor-unlock:not-a-uuid:ashen_hollow"
             })

    assert Repo.get!(Character, character.id).unlocked_anchors == ["lanternwatch"]
    assert Repo.aggregate(AnchorUnlockReceipt, :count) == 0
  end

  test "zone events enqueue one durable unlock intent" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    event = unlock_event(character.id)

    assert :ok =
             AnchorUnlocks.enqueue_zone_events("gloamreach-1", [
               %{type: "interaction_requested", target_id: 1_009},
               event
             ])

    assert Repo.exists?(
             from(job in Oban.Job,
               where:
                 job.worker == "Grimmorts.World.AnchorUnlockWorker" and
                   fragment("?->>'event_key' = ?", job.args, ^event.event_key)
             )
           )
  end

  test "the durable worker synchronizes the active in-zone player" do
    scope = user_scope_fixture()
    character = character_fixture(scope)
    instance_id = "anchor-worker-" <> Ecto.UUID.generate()
    start_supervised!({ZoneServer, instance_id: instance_id})

    assert {:ok, %{network_id: network_id}} =
             ZoneServer.join(
               instance_id,
               %{
                 durable_id: character.id,
                 name: character.name,
                 class_id: character.class_key,
                 unlocked_anchors: ["lanternwatch"]
               },
               self()
             )

    event = unlock_event(character.id)

    assert :ok =
             AnchorUnlockWorker.perform(%Oban.Job{
               args: %{
                 "zone_instance_key" => instance_id,
                 "event" => stringify_keys(event)
               }
             })

    assert eventually(fn ->
             snapshot = ZoneServer.snapshot(instance_id)

             Enum.any?(snapshot.entities, fn entity ->
               entity.id == network_id and
                 entity.unlocked_anchors == ["ashen_hollow", "lanternwatch"]
             end)
           end)
  end

  defp unlock_event(character_id) do
    %{
      type: "anchor_unlocked",
      event_key: "anchor-unlock:#{character_id}:ashen_hollow",
      character_id: character_id,
      actor_id: 10_001,
      entity_id: 1_009,
      anchor_id: "ashen_hollow",
      server_tick: 91
    }
  end

  defp stringify_keys(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  defp eventually(fun, attempts \\ 25)

  defp eventually(_fun, 0), do: false

  defp eventually(fun, attempts) do
    if fun.() do
      true
    else
      Process.sleep(10)
      eventually(fun, attempts - 1)
    end
  end
end
