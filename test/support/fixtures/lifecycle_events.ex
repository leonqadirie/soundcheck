defmodule SoundcheckFixtures.LifecycleEventsLive do
  @moduledoc false
  use Phoenix.LiveView

  alias Phoenix.LiveView.JS

  def render(assigns) do
    ~H"""
    <p phx-mounted={JS.push("seen")}>handled</p>
    <p phx-mounted={JS.push("sen")}>typo</p>
    <p phx-disconnected={JS.push("lost")}>never sent</p>
    <p data-cancel={JS.push("close")}>unknown receiver</p>
    <p phx-click={"seem"}>literal in braces</p>
    <p phx-click={JS.push("other", @opts)}>unknown target</p>
    <form id="a" phx-change="seen" phx-auto-recover="recover"></form>
    <form id="b" phx-change="seen" phx-auto-recover="ignore"></form>
    """
  end

  def handle_event("seen", _params, socket), do: {:noreply, socket}
end
