defmodule SoundcheckFixtures.LocalHelperHookLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket), do: {:ok, listen(socket)}

  defp listen(socket),
    do: attach_hook(socket, :keys, :handle_event, fn _event, _params, s -> {:cont, s} end)

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
end

defmodule SoundcheckFixtures.InfoHooks do
  @moduledoc false
  import Phoenix.LiveView, only: [attach_hook: 4]

  def attach(socket), do: attach_hook(socket, :info, :handle_info, &on_info/2)

  defp on_info(_message, socket), do: {:cont, socket}
end

defmodule SoundcheckFixtures.RemoteCaptureHookLive do
  @moduledoc false
  use Phoenix.LiveView

  # Follow the capture to find the hook even though no direct call names the
  # helper.
  def mount(_params, _session, socket),
    do: {:ok, then(socket, &SoundcheckFixtures.InfoHooks.attach/1)}

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.PlainHelper do
  @moduledoc false

  def label(value), do: value |> to_string() |> String.upcase() |> then(&Enum.join([&1]))
end

defmodule SoundcheckFixtures.NoAttachHelperLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket) do
    {:ok, Phoenix.Component.assign(socket, :label, SoundcheckFixtures.PlainHelper.label(:a))}
  end

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.CycleA do
  @moduledoc false
  def go(socket), do: SoundcheckFixtures.CycleB.go(socket)
  def stop(socket), do: socket
end

defmodule SoundcheckFixtures.CycleB do
  @moduledoc false
  def go(socket), do: SoundcheckFixtures.CycleA.go(socket)
end

defmodule SoundcheckFixtures.CycleLive do
  @moduledoc false
  use Phoenix.LiveView

  # `go/1` calls itself through two modules and never attaches a hook.
  def mount(_params, _session, socket), do: {:ok, SoundcheckFixtures.CycleA.go(socket)}

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.CycleAttachA do
  @moduledoc false
  import Phoenix.LiveView, only: [attach_hook: 4]

  def go(socket) do
    socket = SoundcheckFixtures.CycleAttachB.go(socket)
    attach_hook(socket, :params, :handle_params, fn _p, _u, s -> {:cont, s} end)
  end
end

defmodule SoundcheckFixtures.CycleAttachB do
  @moduledoc false
  def go(socket), do: SoundcheckFixtures.CycleAttachA.go(socket)
end

defmodule SoundcheckFixtures.CycleAttachLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket), do: {:ok, SoundcheckFixtures.CycleAttachB.go(socket)}

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.UndebuggableHelper do
  @moduledoc false
  # Without debug info, soundcheck cannot tell whether this attaches a hook.
  @compile {:debug_info, false}

  def attach(socket), do: socket
end

defmodule SoundcheckFixtures.UnreadableHelperLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket),
    do: {:ok, SoundcheckFixtures.UndebuggableHelper.attach(socket)}

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

# Enter the cycle from either function. Only `back/1` calls `leaf/1`, but
# both must reach its hook.
defmodule SoundcheckFixtures.CycleTail do
  @moduledoc false
  import Phoenix.LiveView, only: [attach_hook: 4]

  def enter(socket), do: back(socket)
  def back(socket), do: socket |> enter() |> leaf()
  def leaf(socket), do: attach_hook(socket, :tail, :handle_info, fn _m, s -> {:cont, s} end)
end

defmodule SoundcheckFixtures.CycleTailEnterLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket), do: {:ok, SoundcheckFixtures.CycleTail.enter(socket)}
  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.CycleTailBackLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket), do: {:ok, SoundcheckFixtures.CycleTail.back(socket)}
  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

# The cycle combines a dynamic hook stage and an unreadable helper. Both
# reasons must reach both functions.
defmodule SoundcheckFixtures.CycleMixed do
  @moduledoc false
  import Phoenix.LiveView, only: [attach_hook: 4]

  def attach(socket, stage) do
    socket |> call_out(stage) |> attach_hook(:mixed, stage, fn _m, s -> {:cont, s} end)
  end

  def call_out(socket, stage) do
    socket |> SoundcheckFixtures.UndebuggableHelper.attach() |> attach(stage)
  end
end

defmodule SoundcheckFixtures.CycleMixedOutLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket),
    do: {:ok, SoundcheckFixtures.CycleMixed.call_out(socket, :handle_info)}

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.CycleMixedAttachLive do
  @moduledoc false
  use Phoenix.LiveView

  def mount(_params, _session, socket),
    do: {:ok, SoundcheckFixtures.CycleMixed.attach(socket, :handle_info)}

  def render(assigns), do: ~H'<button phx-click="x">x</button>'
  def handle_event("x", _params, socket), do: {:noreply, socket}
end

defmodule SoundcheckFixtures.AnonCaptureAttachHelper do
  @moduledoc false
  def attach(socket),
    do: Phoenix.LiveView.attach_hook(socket, :anon, :handle_info, fn _msg, s -> {:cont, s} end)
end

defmodule SoundcheckFixtures.AnonCaptureAttachLive do
  @moduledoc false
  use Phoenix.LiveView

  # The helper call sits inside an anonymous `&` capture.
  def mount(_params, _session, socket),
    do:
      {:ok,
       Enum.reduce(
         [1],
         socket,
         &elem({&1, SoundcheckFixtures.AnonCaptureAttachHelper.attach(&2)}, 1)
       )}

  def render(assigns), do: ~H'<p>x</p>'
end
