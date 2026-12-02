defmodule SoundcheckFixtures.ModalEvents do
  @moduledoc false
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4]

  def attach_hooks(socket) do
    socket
    |> assign(:modal_open?, false)
    |> attach_hook(:modal_events, :handle_event, &on_event/3)
  end

  defp on_event("open_modal", _params, socket) do
    {:halt, assign(socket, :modal_open?, true)}
  end

  defp on_event(_event, _params, socket), do: {:cont, socket}
end

defmodule SoundcheckFixtures.HelperHookComponent do
  @moduledoc false
  use Phoenix.LiveComponent

  def mount(socket) do
    {:ok, SoundcheckFixtures.ModalEvents.attach_hooks(socket)}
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
