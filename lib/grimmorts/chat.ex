defmodule Grimmorts.Chat do
  @moduledoc """
  Durable moderation evidence for accepted authenticated chat.

  Records snapshot display names so deleting a character cannot erase the
  evidence needed to investigate abuse. Delivery only proceeds after the
  record commits.
  """

  alias Grimmorts.Chat.ModerationRecord
  alias Grimmorts.Repo

  @spec record_message(:system, map()) ::
          {:ok, ModerationRecord.t()} | {:error, Ecto.Changeset.t()}
  def record_message(:system, attrs) when is_map(attrs) do
    %ModerationRecord{}
    |> ModerationRecord.changeset(attrs)
    |> Repo.insert()
  end
end
