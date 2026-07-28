defmodule Grimmorts.Economy do
  @moduledoc """
  An append-only, idempotent currency ledger.

  Every balance mutation locks the affected character rows before it inspects or
  writes ledger entries. Multi-character splits lock characters in UUID order,
  preflight every resulting balance, and then apply the complete batch in one
  transaction. That makes party rewards and hireling charges all-or-nothing.
  """

  import Ecto.Changeset
  import Ecto.Query, warn: false

  alias Ecto.Adapters.SQL
  alias Grimmorts.Accounts.Scope
  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character
  alias Grimmorts.Economy.CurrencyEntry
  alias Grimmorts.Repo

  @type batch_result ::
          {:ok, :applied | :already_applied, [struct()]}
          | {:error, :insufficient_funds | :idempotency_conflict | :no_participants}

  def list_entries(%Scope{} = scope, character_id) do
    character = Characters.get_character!(scope, character_id)

    CurrencyEntry
    |> where([entry], entry.character_id == ^character.id)
    |> order_by([entry], desc: entry.inserted_at)
    |> Repo.all()
  end

  @doc """
  Applies a single scoped ledger entry.

  Replaying the same character/idempotency-key pair returns the original entry
  without changing the balance a second time.
  """
  def apply_entry(%Scope{} = scope, character_id, attrs) do
    character = Characters.get_character!(scope, character_id)
    apply_entry(character.id, attrs)
  end

  @doc false
  def apply_entry(character_id, attrs) when is_binary(character_id) and is_map(attrs) do
    draft_changeset =
      %CurrencyEntry{character_id: character_id}
      |> CurrencyEntry.changeset(put_balance_after(attrs, 0))

    if draft_changeset.valid? do
      idempotency_key = get_field(draft_changeset, :idempotency_key)
      amount = get_field(draft_changeset, :amount)

      transact_or_run(fn ->
        locked_character = lock_character(character_id)

        case entry_for(locked_character.id, idempotency_key) do
          %CurrencyEntry{} = existing_entry ->
            {:ok, existing_entry}

          nil ->
            insert_entry(locked_character, amount, attrs)
        end
      end)
    else
      {:error, draft_changeset}
    end
  end

  @doc """
  Splits kill coin between eligible human characters with exact conservation.

  Integer remainders go to the first character IDs in stable UUID order, so a
  replay derives the identical per-character entries.
  """
  @spec split_kill_coin([Ecto.UUID.t()], non_neg_integer(), String.t(), map()) :: batch_result()
  def split_kill_coin(character_ids, total_coin, reward_key, metadata \\ %{})
      when is_integer(total_coin) and total_coin >= 0 do
    apply_split(
      character_ids,
      total_coin,
      "kill_reward:#{reward_key}",
      "kill_reward",
      metadata,
      :credit
    )
  end

  @doc """
  Charges a contract fee across all human party members atomically.

  If any member cannot pay their deterministic share, no balance or ledger
  entry is changed.
  """
  @spec charge_party([Ecto.UUID.t()], non_neg_integer(), String.t(), map()) :: batch_result()
  def charge_party(character_ids, total_fee, billing_key, metadata \\ %{})
      when is_integer(total_fee) and total_fee >= 0 do
    apply_split(
      character_ids,
      total_fee,
      "hireling_fee:#{billing_key}",
      "hireling_contract",
      metadata,
      :debit
    )
  end

  @doc """
  Returns deterministic `{character_id, share}` pairs whose shares sum exactly
  to `total`.
  """
  def split_shares(character_ids, total)
      when is_list(character_ids) and is_integer(total) and total >= 0 do
    ids = character_ids |> Enum.uniq() |> Enum.sort()

    case ids do
      [] ->
        []

      _ ->
        base = div(total, length(ids))
        remainder = rem(total, length(ids))

        ids
        |> Enum.with_index()
        |> Enum.map(fn {character_id, index} ->
          {character_id, base + if(index < remainder, do: 1, else: 0)}
        end)
    end
  end

  defp apply_split(character_ids, total, batch_key, reason, metadata, direction) do
    shares = split_shares(character_ids, total)

    cond do
      shares == [] ->
        {:error, :no_participants}

      total == 0 ->
        {:ok, :already_applied, []}

      true ->
        transact_or_run(fn ->
          lock_batch_key(batch_key)

          locked_characters =
            shares
            |> Enum.map(&elem(&1, 0))
            |> lock_characters()

          effective_shares = Enum.reject(shares, fn {_character_id, share} -> share == 0 end)

          existing_entries =
            Repo.all(
              from(entry in CurrencyEntry,
                where: entry.idempotency_key == ^batch_key,
                order_by: [asc: entry.character_id]
              )
            )

          case idempotency_state(existing_entries, effective_shares) do
            :all_existing ->
              if existing_batch_matches?(
                   existing_entries,
                   shares,
                   direction,
                   total
                 ) do
                {:ok, {:already_applied, existing_entries}}
              else
                {:error, :idempotency_conflict}
              end

            :partially_existing ->
              {:error, :idempotency_conflict}

            :new ->
              character_by_id = Map.new(locked_characters, &{&1.id, &1})

              amounts =
                Enum.map(effective_shares, fn {character_id, share} ->
                  signed_amount = if direction == :credit, do: share, else: -share
                  {Map.fetch!(character_by_id, character_id), signed_amount}
                end)

              with :ok <- ensure_balances_non_negative(amounts),
                   {:ok, entries} <-
                     apply_amounts(amounts, batch_key, reason, metadata, total, direction) do
                {:ok, {:applied, entries}}
              end
          end
        end)
        |> normalize_batch_result()
    end
  end

  defp lock_character(character_id) do
    Repo.one!(
      from(character in Character,
        where: character.id == ^character_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_characters(character_ids) do
    Repo.all(
      from(character in Character,
        where: character.id in ^character_ids,
        order_by: [asc: character.id],
        lock: "FOR UPDATE"
      )
    )
  end

  defp entry_for(character_id, idempotency_key) do
    Repo.get_by(CurrencyEntry,
      character_id: character_id,
      idempotency_key: idempotency_key
    )
  end

  defp insert_entry(character, amount, attrs) do
    new_balance = character.coin + amount

    if new_balance < 0 do
      {:error, :insufficient_funds}
    else
      with {:ok, _character} <-
             character
             |> change(coin: new_balance)
             |> Repo.update(),
           {:ok, entry} <-
             %CurrencyEntry{character_id: character.id}
             |> CurrencyEntry.changeset(put_balance_after(attrs, new_balance))
             |> Repo.insert() do
        {:ok, entry}
      end
    end
  end

  defp idempotency_state([], _shares), do: :new

  defp idempotency_state(entries, shares) do
    existing_ids = entries |> Enum.map(& &1.character_id) |> MapSet.new()
    expected_ids = shares |> Enum.map(&elem(&1, 0)) |> MapSet.new()

    if MapSet.equal?(existing_ids, expected_ids), do: :all_existing, else: :partially_existing
  end

  defp existing_batch_matches?(entries, shares, direction, total) do
    expected =
      shares
      |> Enum.reject(fn {_character_id, share} -> share == 0 end)
      |> Map.new(fn {character_id, share} ->
        {character_id, if(direction == :credit, do: share, else: -share)}
      end)

    Enum.all?(entries, fn entry ->
      entry.amount == Map.fetch!(expected, entry.character_id) and
        entry.metadata["batch_total"] == total and
        entry.metadata["direction"] == Atom.to_string(direction)
    end)
  end

  defp lock_batch_key(batch_key) do
    SQL.query!(
      Repo,
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      [batch_key]
    )
  end

  defp ensure_balances_non_negative(amounts) do
    if Enum.all?(amounts, fn {character, amount} -> character.coin + amount >= 0 end),
      do: :ok,
      else: {:error, :insufficient_funds}
  end

  defp apply_amounts(amounts, batch_key, reason, metadata, total, direction) do
    Enum.reduce_while(amounts, {:ok, []}, fn {character, amount}, {:ok, entries} ->
      # Zero-value shares are intentionally not ledger rows because the ledger
      # constraint requires non-zero mutations. Their locked balances still
      # participate in the all-or-nothing preflight.
      if amount == 0 do
        {:cont, {:ok, entries}}
      else
        new_balance = character.coin + amount

        attrs = %{
          idempotency_key: batch_key,
          reason: reason,
          amount: amount,
          balance_after: new_balance,
          metadata:
            Map.merge(metadata, %{
              "batch_total" => total,
              "direction" => Atom.to_string(direction)
            })
        }

        with {:ok, _updated_character} <-
               character
               |> change(coin: new_balance)
               |> Repo.update(),
             {:ok, entry} <-
               %CurrencyEntry{character_id: character.id}
               |> CurrencyEntry.changeset(attrs)
               |> Repo.insert() do
          {:cont, {:ok, [entry | entries]}}
        else
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp normalize_batch_result({:ok, {status, entries}}), do: {:ok, status, entries}
  defp normalize_batch_result({:error, reason}), do: {:error, reason}

  defp transact_or_run(fun) do
    if Repo.in_transaction?(), do: fun.(), else: Repo.transact(fun)
  end

  defp put_balance_after(attrs, balance) do
    if Enum.any?(Map.keys(attrs), &is_binary/1) do
      Map.put(attrs, "balance_after", balance)
    else
      Map.put(attrs, :balance_after, balance)
    end
  end
end
