defmodule GrimmortsWeb.CharacterLive do
  use GrimmortsWeb, :live_view

  alias Grimmorts.Characters
  alias Grimmorts.Characters.Character

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    characters = Characters.list_characters(scope)

    {:ok,
     socket
     |> assign(:page_title, "Character roster")
     |> assign(:class_options, Character.class_options())
     |> assign(:roster_count, length(characters))
     |> assign_character_form()
     |> stream(:characters, characters)}
  end

  @impl true
  def handle_event("validate", %{"character" => params}, socket) do
    form =
      socket.assigns.current_scope
      |> Characters.change_character(params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("create", %{"character" => params}, socket) do
    case Characters.create_character(socket.assigns.current_scope, params) do
      {:ok, character} ->
        {:noreply,
         socket
         |> stream_insert(:characters, character)
         |> update(:roster_count, &(&1 + 1))
         |> assign_character_form()
         |> put_flash(:info, "#{character.name} is ready for the road.")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, action: :insert))}
    end
  end

  def handle_event("select", %{"id" => id}, socket) do
    case Characters.select_character(socket.assigns.current_scope, id) do
      {:ok, character} ->
        characters = Characters.list_characters(socket.assigns.current_scope)

        {:noreply,
         socket
         |> stream(:characters, characters, reset: true)
         |> put_flash(:info, "#{character.name} selected.")}

      {:error, changeset} ->
        {:noreply,
         put_flash(socket, :error, "Could not select character: #{inspect(changeset.errors)}")}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case Characters.delete_character(socket.assigns.current_scope, id) do
      {:ok, character} ->
        {:noreply,
         socket
         |> stream_delete(:characters, character)
         |> update(:roster_count, &max(&1 - 1, 0))
         |> assign_character_form()
         |> put_flash(:info, "#{character.name} was deleted.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "That character could not be deleted.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section id="character-roster-page" class="space-y-8">
        <div class="overflow-hidden rounded-3xl border border-amber-200/20 bg-slate-950 text-slate-100 shadow-2xl shadow-slate-950/30">
          <div class="relative isolate px-6 py-8 sm:px-8">
            <div class="absolute inset-0 -z-10 bg-[radial-gradient(circle_at_top_right,rgba(245,158,11,0.2),transparent_45%),linear-gradient(145deg,rgba(30,41,59,0.9),rgba(2,6,23,1))]" />
            <div class="flex items-start justify-between gap-6">
              <div>
                <p class="text-xs font-bold uppercase tracking-[0.28em] text-amber-300">
                  Grimmorts
                </p>
                <h1 class="mt-2 text-3xl font-black tracking-tight text-white">Choose your path</h1>
                <p class="mt-2 max-w-xl text-sm leading-6 text-slate-300">
                  Eight lives may answer the call. Each begins at the Gloamreach bind shrine.
                </p>
              </div>
              <div
                id="roster-capacity"
                class="shrink-0 rounded-2xl border border-white/10 bg-white/5 px-4 py-3 text-center backdrop-blur"
              >
                <span class="block text-2xl font-black text-amber-300">{@roster_count}/8</span>
                <span class="text-[0.65rem] font-bold uppercase tracking-widest text-slate-400">
                  slots
                </span>
              </div>
            </div>
          </div>
        </div>

        <div class="grid gap-8 lg:grid-cols-[minmax(0,1fr)_18rem]">
          <div id="character-roster" phx-update="stream" class="grid gap-4">
            <div
              id="empty-roster"
              class="hidden only:block rounded-3xl border border-dashed border-slate-300 bg-slate-50 px-8 py-12 text-center"
            >
              <div class="mx-auto flex size-12 items-center justify-center rounded-2xl bg-amber-100 text-amber-700">
                <.icon name="hero-sparkles" class="size-6" />
              </div>
              <p class="mt-4 font-bold text-slate-900">Your story has not begun yet.</p>
              <p class="mt-1 text-sm text-slate-500">Create a hero to claim the first open slot.</p>
            </div>

            <article
              :for={{dom_id, character} <- @streams.characters}
              id={dom_id}
              data-character-name={character.name}
              class={[
                "group rounded-3xl border bg-white p-5 shadow-sm transition duration-200 hover:-translate-y-0.5 hover:shadow-xl",
                if(character.selected_at,
                  do: "border-amber-400 ring-2 ring-amber-200/60",
                  else: "border-slate-200"
                )
              ]}
            >
              <div class="flex items-center gap-4">
                <div class="flex size-14 shrink-0 items-center justify-center rounded-2xl bg-slate-900 text-lg font-black text-amber-300 shadow-inner">
                  {String.first(character.name)}
                </div>
                <div class="min-w-0 flex-1">
                  <div class="flex flex-wrap items-center gap-2">
                    <h2 class="truncate text-lg font-black text-slate-950">{character.name}</h2>
                    <span
                      :if={character.selected_at}
                      id={"selected-#{character.id}"}
                      class="rounded-full bg-amber-100 px-2.5 py-1 text-[0.65rem] font-black uppercase tracking-wider text-amber-800"
                    >
                      Selected
                    </span>
                  </div>
                  <p class="mt-0.5 text-sm font-medium capitalize text-slate-500">
                    Level {character.level} {character.class_key} · Slot {character.slot}
                  </p>
                  <div class="mt-3 h-1.5 overflow-hidden rounded-full bg-slate-100">
                    <div class="h-full w-[8%] rounded-full bg-gradient-to-r from-amber-400 to-orange-500" />
                  </div>
                </div>
                <div class="flex shrink-0 items-center gap-2">
                  <.link
                    :if={character.selected_at}
                    id={"enter-realm-character-#{character.id}"}
                    navigate={~p"/game"}
                    class="rounded-xl bg-gradient-to-r from-amber-500 to-orange-500 px-3.5 py-2 text-sm font-black text-slate-950 shadow-lg shadow-amber-500/20 transition hover:brightness-110 focus:outline-none focus:ring-2 focus:ring-amber-500 focus:ring-offset-2"
                  >
                    Enter realm
                  </.link>
                  <button
                    :if={!character.selected_at}
                    id={"select-character-#{character.id}"}
                    type="button"
                    phx-click="select"
                    phx-value-id={character.id}
                    class="rounded-xl bg-slate-900 px-3.5 py-2 text-sm font-bold text-white transition hover:bg-amber-600 focus:outline-none focus:ring-2 focus:ring-amber-500 focus:ring-offset-2"
                  >
                    Select
                  </button>
                  <button
                    id={"delete-character-#{character.id}"}
                    type="button"
                    phx-click="delete"
                    phx-value-id={character.id}
                    data-confirm={"Permanently delete #{character.name} and every item they carry?"}
                    aria-label={"Delete #{character.name}"}
                    class="rounded-xl border border-slate-200 p-2 text-slate-400 transition hover:border-red-200 hover:bg-red-50 hover:text-red-600 focus:outline-none focus:ring-2 focus:ring-red-500"
                  >
                    <.icon name="hero-trash" class="size-5" />
                  </button>
                </div>
              </div>
            </article>
          </div>

          <aside class="h-fit rounded-3xl border border-slate-200 bg-white p-5 shadow-sm">
            <div class="flex items-center gap-3">
              <div class="flex size-10 items-center justify-center rounded-xl bg-amber-100 text-amber-700">
                <.icon name="hero-plus" class="size-5" />
              </div>
              <div>
                <h2 class="font-black text-slate-950">Create a hero</h2>
                <p class="text-xs text-slate-500">The first open slot is assigned.</p>
              </div>
            </div>

            <.form
              for={@form}
              id="character-form"
              phx-change="validate"
              phx-submit="create"
              class="mt-5 space-y-4"
            >
              <.input
                field={@form[:name]}
                type="text"
                label="Character name"
                autocomplete="off"
                maxlength="20"
                placeholder="Aldren"
                required
              />
              <.input
                field={@form[:class_key]}
                type="select"
                label="Class"
                prompt="Choose a calling"
                options={@class_options}
                required
              />
              <button
                id="create-character-button"
                type="submit"
                disabled={@roster_count >= 8}
                phx-disable-with="Forging hero..."
                class="w-full rounded-xl bg-gradient-to-r from-amber-500 to-orange-500 px-4 py-3 text-sm font-black text-slate-950 shadow-lg shadow-amber-500/20 transition hover:brightness-110 focus:outline-none focus:ring-2 focus:ring-amber-500 focus:ring-offset-2 disabled:cursor-not-allowed disabled:grayscale disabled:opacity-50"
              >
                Create character
              </button>
            </.form>
          </aside>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp assign_character_form(socket) do
    assign(socket, :form, to_form(Characters.change_character(socket.assigns.current_scope)))
  end
end
