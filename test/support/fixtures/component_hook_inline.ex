defmodule SoundcheckFixtures.InlineHookComponent do
  @moduledoc false
  use Phoenix.LiveComponent

  def mount(socket) do
    socket =
      socket
      |> assign(:modal_open?, false)
      |> Phoenix.LiveView.attach_hook(:modal_events, :handle_event, fn
        "open_modal", _params, socket ->
          {:halt, assign(socket, :modal_open?, true)}

        _event, _params, socket ->
          {:cont, socket}
      end)

    {:ok, socket}
  end

  def render(assigns) do
    ~H"""
    <div>
      <button phx-click="open_modal" phx-target={@myself}>Open modal</button>
      <p :if={@modal_open?}>Modal is open</p>
    </div>
    """
  end
end
