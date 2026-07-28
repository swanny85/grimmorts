defmodule GrimmortsWeb.NativeApiJSON do
  @moduledoc false

  alias Grimmorts.Accounts.User
  alias Grimmorts.{Characters, Content}
  alias Grimmorts.Characters.Character

  def session(%User{} = user, characters, token \\ nil) when is_list(characters) do
    session =
      %{authenticated: true}
      |> maybe_put_token(token)

    %{
      api_version: 1,
      account: account(user),
      session: session,
      characters: Enum.map(characters, &character/1),
      classes: classes(),
      roster_capacity: Characters.max_slots(),
      selected_character_id: selected_character_id(characters)
    }
  end

  def roster(characters, created_character \\ nil) when is_list(characters) do
    %{
      api_version: 1,
      characters: Enum.map(characters, &character/1),
      classes: classes(),
      roster_capacity: Characters.max_slots(),
      selected_character_id: selected_character_id(characters)
    }
    |> maybe_put_created_character(created_character)
  end

  def game_session(token, bootstrap) when is_binary(token) and is_map(bootstrap) do
    %{
      api_version: 1,
      game_session: %{
        token: token,
        socket_path: "/game_socket",
        protocol_version: Grimmorts.GameSession.protocol_version(),
        expires_in: Grimmorts.GameSession.expires_in_seconds()
      },
      bootstrap: bootstrap
    }
  end

  def error(code, message, details \\ %{}) when is_atom(code) and is_binary(message) do
    %{
      error: %{
        code: Atom.to_string(code),
        message: message,
        details: details
      }
    }
  end

  def changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, options} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        options
        |> Keyword.get(String.to_existing_atom(key), key)
        |> to_string()
      end)
    end)
  end

  defp account(user) do
    %{
      id: user.id,
      email: user.email,
      confirmed: not is_nil(user.confirmed_at)
    }
  end

  defp character(character) do
    %{
      id: character.id,
      slot: character.slot,
      name: character.name,
      class_key: character.class_key,
      level: character.level,
      experience: character.experience,
      zone_key: character.zone_key,
      selected: not is_nil(character.selected_at)
    }
  end

  defp classes do
    Enum.map(Character.classes(), &Content.fetch!("classes", &1))
  end

  defp selected_character_id(characters) do
    case Enum.find(characters, & &1.selected_at) do
      nil -> nil
      character -> character.id
    end
  end

  defp maybe_put_token(session, nil), do: session
  defp maybe_put_token(session, token), do: Map.put(session, :token, token)

  defp maybe_put_created_character(response, nil), do: response

  defp maybe_put_created_character(response, character) do
    Map.put(response, :character, character(character))
  end
end
