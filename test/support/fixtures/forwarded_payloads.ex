defmodule SoundcheckFixtures.ForwardedPayloadsLive do
  @moduledoc false
  use Phoenix.LiveView

  alias Phoenix.LiveView.JS

  def render(assigns) do
    ~H"""
    <.action event="save" />
    <.action event={JS.push("save", value: %{id: @id})} />
    <.action event={@dynamic} />
    <.with_id event="save" />
    """
  end

  defp action(assigns) do
    ~H"""
    <button phx-click={@event}>Save</button>
    <button phx-click={@event}>Save again</button>
    """
  end

  defp with_id(assigns), do: ~H'<button phx-click={@event} phx-value-id="1">Save</button>'

  def handle_event("save", %{"id" => _id}, socket), do: {:noreply, socket}
end
