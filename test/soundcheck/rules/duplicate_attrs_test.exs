defmodule Soundcheck.Rules.DuplicateAttrsTest do
  # HTML keeps the last of duplicate attributes, even when it is bare, so
  # checks that read one attribute must read the last occurrence.
  use Soundcheck.CheckCase

  alias Soundcheck.Rules.Components.InvalidLiveComponent
  alias Soundcheck.Rules.Forms.FormWithoutRecovery
  alias Soundcheck.Rules.Streams.StreamChildWithoutId

  defp live_view(template) do
    """
    defmodule DemoWeb.PageLive do
      use Phoenix.LiveView

      def render(assigns) do
        ~H\"\"\"
        #{template}
        \"\"\"
      end
    end
    """
  end

  defp messages(check, template), do: Enum.map(analyze(check, live_view(template)), & &1.message)

  test "a bare phx-auto-recover after \"ignore\" does not opt the form out" do
    template = ~s|<form phx-submit="save" phx-auto-recover="ignore" phx-auto-recover></form>|
    assert [message] = messages(FormWithoutRecovery, template)
    assert message =~ "This form has no `id`"
  end

  test "a bare id after a literal one leaves the stream child without an id" do
    template =
      ~s|<ul id="items" phx-update="stream"><li :for={{id, i} <- @streams.items} id="x" id>{i}</li></ul>|

    assert [message] = messages(StreamChildWithoutId, template)
    assert message =~ "has no `id`"
  end

  test "a bare module after an expression leaves live_component without a module to check" do
    assert messages(InvalidLiveComponent, ~s|<.live_component module={String} id="a" module />|) ==
             []
  end
end
