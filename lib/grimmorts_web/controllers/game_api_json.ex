defmodule GrimmortsWeb.GameApiJSON do
  @moduledoc false

  alias Grimmorts.Inventory
  alias Grimmorts.Inventory.InventorySlot
  alias Grimmorts.Loot.{LootAllocation, PublicDrop}

  def bootstrap(state) do
    %{
      api_version: 1,
      server_time: iso8601(state.server_time),
      session: %{
        socket_path: "/game_socket",
        protocol_version: state.protocol_version
      },
      character: character(state.character),
      zone_assignment: zone_assignment(state.zone_assignment),
      party: party(state.party, state.hireling_entity_ids),
      recruiter: recruiter(state.recruiter),
      inventory: inventory(state.inventory_slots),
      quests: Enum.map(state.quest_progress, &quest/1),
      pending_loot: Enum.map(state.pending_loot, &loot_offer/1),
      public_loot: Enum.map(state.public_loot, &public_drop/1)
    }
  end

  def recruiter(state) do
    recruiter = state.recruiter

    %{
      id: recruiter.id,
      name: recruiter.name,
      zone_key: recruiter.zone_key,
      position: recruiter.position,
      radius: recruiter.radius,
      qualified: state.qualified?,
      unavailable_reason: qualification_reason(state.qualification),
      billing_period_seconds: Grimmorts.Groups.RecruiterCatalog.billing_period_seconds(),
      offerings: Enum.map(state.offerings, &offering/1),
      unavailable_offerings: Enum.map(state.unavailable_offerings, &unavailable_offering/1)
    }
  end

  def hireling_recruited(result, entity_id) do
    %{
      status: "recruited",
      party_id: result.party.id,
      hireling: hireling_contract(result.contract, entity_id)
    }
  end

  def hireling_dismissed(contract) do
    %{
      status: "dismissed",
      party_id: contract.party_id,
      hireling: hireling_contract(contract, nil)
    }
  end

  def loot_decision({:offer_expired, allocation}) do
    %{
      status: "offer_expired",
      loot: loot_offer(allocation)
    }
  end

  def loot_decision(%LootAllocation{} = allocation) do
    %{
      status: allocation.status,
      loot: loot_offer(allocation)
    }
  end

  def bag_drop(%PublicDrop{} = drop) do
    %{
      status: "dropped",
      drop: public_drop(drop)
    }
  end

  def bag_destroyed(item) do
    %{
      status: "destroyed",
      item_id: item.id
    }
  end

  def item_moved(slot) do
    %{
      status: "moved",
      item_id: slot.item_instance_id,
      destination: %{
        location: slot.location,
        equipment_slot: slot.equipment_slot,
        container_item_id: slot.container_item_id,
        slot_index: slot.slot_index
      }
    }
  end

  def public_loot_claimed(drop) do
    %{
      status: "claimed",
      drop: public_drop(drop)
    }
  end

  def error(code, details \\ %{}) do
    %{
      error: %{
        code: Atom.to_string(code),
        message: error_message(code),
        details: details
      }
    }
  end

  defp character(character) do
    %{
      id: character.id,
      name: character.name,
      class_key: character.class_key,
      level: character.level,
      experience: character.experience,
      experience_debt: character.experience_debt,
      coin: character.coin,
      zone_key: character.zone_key,
      position: %{
        x: character.position_x,
        y: character.position_y,
        z: character.position_z
      },
      bind_zone_key: character.bind_zone_key,
      unlocked_anchors: character.unlocked_anchors
    }
  end

  defp zone_assignment(nil), do: nil

  defp zone_assignment(assignment) do
    %{
      zone_key: assignment.zone_key,
      zone_instance_key: assignment.zone_instance_key,
      status: assignment.status,
      fencing_generation: assignment.fencing_generation,
      checkpoint: assignment.checkpoint,
      checkpointed_at: iso8601(assignment.checkpointed_at)
    }
  end

  defp party(nil, _entity_ids), do: nil

  defp party(party, entity_ids) do
    %{
      id: party.id,
      leader_character_id: party.leader_character_id,
      capacity: 6,
      members:
        Enum.map(party.members, fn membership ->
          %{
            character: character(membership.character),
            role: membership.role,
            joined_at: iso8601(membership.joined_at)
          }
        end),
      hirelings:
        party.hireling_contracts
        |> Enum.filter(&(&1.status in ["active", "grace"]))
        |> Enum.map(fn contract ->
          hireling_contract(contract, Map.get(entity_ids, contract.id))
        end)
    }
  end

  defp hireling_contract(contract, entity_id) do
    offering =
      case Grimmorts.Groups.RecruiterCatalog.fetch(contract.npc_key) do
        {:ok, offering} -> offering
        {:error, :hireling_not_found} -> nil
      end

    %{
      id: contract.id,
      entity_id: entity_id,
      npc_key: contract.npc_key,
      name: offering && offering.name,
      class_key: offering && offering.class_key,
      role_key: contract.role_key,
      status: contract.status,
      periodic_fee: contract.periodic_fee,
      next_charge_at: iso8601(contract.next_charge_at),
      dismiss_at: iso8601(contract.dismiss_at),
      actions: %{
        dismiss: %{
          method: "DELETE",
          path: "/api/game/hirelings/#{contract.id}"
        }
      }
    }
  end

  defp offering(offering) do
    offering_details(offering)
    |> Map.merge(%{
      available: true,
      unavailable_reason: nil,
      action: %{
        method: "POST",
        path: "/api/game/hirelings",
        body: %{catalog_id: offering.id}
      }
    })
  end

  defp unavailable_offering(%{offering: offering, reason: reason}) do
    offering_details(offering)
    |> Map.merge(%{
      available: false,
      unavailable_reason: Atom.to_string(reason)
    })
  end

  defp offering_details(offering) do
    %{
      id: offering.id,
      name: offering.name,
      class_key: offering.class_key,
      role_key: offering.role_key,
      periodic_fee: offering.periodic_fee,
      summary: offering.summary
    }
  end

  defp qualification_reason(:ok), do: nil
  defp qualification_reason({:error, reason}), do: Atom.to_string(reason)

  defp inventory(slots) do
    equipment =
      Enum.map(Inventory.equipment_slots(), fn equipment_slot ->
        slot =
          Enum.find(slots, fn slot ->
            slot.location == "equipment" and slot.equipment_slot == equipment_slot
          end)

        %{
          slot: equipment_slot,
          item: slot_item(slot)
        }
      end)

    bag_contents =
      slots
      |> Enum.filter(&(&1.location == "bag_content"))
      |> Enum.group_by(& &1.container_item_id)

    bags =
      Enum.map(0..(Inventory.bag_slot_count() - 1), fn slot_index ->
        bag_slot =
          Enum.find(slots, fn slot ->
            slot.location == "bag" and slot.slot_index == slot_index
          end)

        bag =
          case bag_slot do
            %InventorySlot{} ->
              item = item(bag_slot.item_instance)

              Map.put(
                item,
                :contents,
                bag_contents
                |> Map.get(bag_slot.item_instance_id, [])
                |> Enum.sort_by(& &1.slot_index)
                |> Enum.map(fn content_slot ->
                  %{
                    slot_index: content_slot.slot_index,
                    item: item(content_slot.item_instance)
                  }
                end)
              )

            nil ->
              nil
          end

        %{slot_index: slot_index, bag: bag}
      end)

    %{
      equipment: equipment,
      bags: bags,
      equipment_slot_count: length(equipment),
      bag_slot_count: length(bags),
      move_contract: %{
        method: "POST",
        path_template: "/api/game/items/{item_id}/move",
        body: %{
          destination: %{
            location: "equipment | bag | bag_content | inventory",
            equipment_slot: "required for equipment",
            container_item_id: "required for bag_content",
            slot_index: "required for bag, bag_content, or inventory"
          }
        }
      }
    }
  end

  defp slot_item(nil), do: nil
  defp slot_item(%InventorySlot{} = slot), do: item(slot.item_instance)

  defp item(item) do
    %{
      id: item.id,
      template_key: item.template_key,
      quantity: item.quantity,
      durability: item.durability,
      container_capacity: item.container_capacity,
      metadata: item.metadata,
      actions: item_actions(item)
    }
  end

  defp item_actions(%{container_capacity: capacity, id: id}) when is_integer(capacity) do
    %{
      move: %{method: "POST", path: "/api/game/items/#{id}/move"},
      drop: %{method: "POST", path: "/api/game/bags/#{id}/drop"},
      destroy: %{method: "DELETE", path: "/api/game/bags/#{id}"}
    }
  end

  defp item_actions(%{id: id}) do
    %{move: %{method: "POST", path: "/api/game/items/#{id}/move"}}
  end

  defp quest(progress) do
    %{
      id: progress.id,
      quest_key: progress.quest_key,
      status: progress.status,
      objectives: progress.objectives,
      completed_at: iso8601(progress.completed_at)
    }
  end

  defp loot_offer(allocation) do
    %{
      id: allocation.id,
      source_key: allocation.source_key,
      template_key: allocation.template_key,
      status: allocation.status,
      offered_at: iso8601(allocation.offered_at),
      releases_at: iso8601(allocation.releases_at),
      decided_at: iso8601(allocation.decided_at),
      actions: %{
        take: %{
          method: "POST",
          path: "/api/game/loot/#{allocation.id}/decision",
          body: %{decision: "taken"}
        },
        leave: %{
          method: "POST",
          path: "/api/game/loot/#{allocation.id}/decision",
          body: %{decision: "released"}
        }
      }
    }
  end

  defp public_drop(drop) do
    %{
      id: drop.id,
      item_instance_id: drop.item_instance_id,
      item: loaded_drop_item(drop),
      zone_key: drop.zone_key,
      zone_instance_key: drop.zone_instance_key,
      position: %{x: drop.position_x, y: drop.position_y, z: drop.position_z},
      owner_until: iso8601(drop.owner_until),
      expires_at: iso8601(drop.expires_at),
      actions: %{
        claim: %{
          method: "POST",
          path: "/api/game/public-loot/#{drop.id}/claim"
        }
      }
    }
  end

  defp loaded_drop_item(%{item_instance: %Ecto.Association.NotLoaded{}}), do: nil
  defp loaded_drop_item(%{item_instance: nil}), do: nil
  defp loaded_drop_item(%{item_instance: item_instance}), do: item(item_instance)

  defp iso8601(nil), do: nil
  defp iso8601(datetime), do: DateTime.to_iso8601(datetime)

  defp error_message(:character_required), do: "Select a character before entering the realm."
  defp error_message(:catalog_id_required), do: "Choose a hireling from the recruiter catalog."
  defp error_message(:destination_required), do: "Choose an inventory destination."
  defp error_message(:drop_not_found), do: "That public loot drop could not be found."
  defp error_message(:hireling_not_found), do: "That hireling contract could not be found."
  defp error_message(:not_party_leader), do: "Only the party leader can manage hirelings."
  defp error_message(:party_full), do: "The party already contains six humans and hirelings."
  defp error_message(:role_filled), do: "That party role is already filled."

  defp error_message(:recruiter_too_far),
    do: "Return to the Lanternwatch recruiter before hiring a companion."

  defp error_message(:recruiter_wrong_zone),
    do: "This recruiter is only available in Gloamreach."

  defp error_message(:recruiter_location_unavailable),
    do: "Your authoritative location is not available."

  defp error_message(:invalid_decision), do: "Decision must be taken or released."
  defp error_message(:confirmation_required), do: "Bag destruction requires confirmation."
  defp error_message(:allocation_not_found), do: "Loot offer was not found."
  defp error_message(:already_decided), do: "Loot offer has already been decided."
  defp error_message(:bag_not_found), do: "Bag was not found."

  defp error_message(:bag_not_found_or_not_equipped),
    do: "Bag was not found in an equipped bag slot."

  defp error_message(code), do: code |> Atom.to_string() |> String.replace("_", " ")
end
