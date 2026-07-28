defmodule Grimmorts.Chat.Commands do
  @moduledoc """
  Parses the supported slash-command surface without creating atoms from input.
  """

  @commands %{
    "invite" => :invite,
    "accept" => :accept,
    "decline" => :decline,
    "leave" => :leave,
    "kick" => :kick,
    "promote" => :promote,
    "group" => :group,
    "say" => :say,
    "tell" => :tell,
    "reply" => :reply,
    "help" => :help
  }

  @spec parse(String.t()) ::
          {:message, String.t()} | {:command, atom(), [String.t()]} | {:error, atom()}
  def parse("/" <> command_line) do
    case String.split(command_line, ~r/\s+/, trim: true) do
      [name | args] ->
        case Map.fetch(@commands, String.downcase(name)) do
          {:ok, command} -> {:command, command, args}
          :error -> {:error, :unknown_command}
        end

      [] ->
        {:error, :empty_command}
    end
  end

  def parse(message) when is_binary(message), do: {:message, message}
end
