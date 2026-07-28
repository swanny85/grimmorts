defmodule GrimmortsWeb.GameLive do
  use GrimmortsWeb, :live_view

  alias Grimmorts.{Characters, GameSession}

  @impl true
  def mount(_params, _session, socket) do
    current_scope = socket.assigns.current_scope

    case Characters.get_selected_character(current_scope) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Choose a character before entering the realm.")
         |> redirect(to: ~p"/characters")}

      character ->
        {:ok,
         socket
         |> assign(:page_title, "Gloamreach")
         |> assign(:player_name, character.name)
         |> assign(:class_key, character.class_key)
         |> assign(:level, character.level)
         |> assign(
           :game_token,
           GameSession.sign(current_scope.user.id, character.id)
         )}
    end
  end
end
