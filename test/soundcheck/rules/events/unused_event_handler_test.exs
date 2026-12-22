defmodule Soundcheck.Rules.Events.UnusedEventHandlerTest do
  use Soundcheck.CheckCase

  import Soundcheck.HeexCase, only: [text_at: 2]

  alias Soundcheck.Rules.Events.UnusedEventHandler

  @events "test/support/fixtures/events.ex"
  @dead "test/support/fixtures/dead_handlers.ex"

  defp fixture(path), do: [{path, File.read!(path)}]

  describe "UnusedEventHandler (SC0102)" do
    test "fires on a handler nothing emits, in a closed world" do
      assert [diagnostic] = analyze(UnusedEventHandler, fixture(@dead))
      assert diagnostic.message =~ ~S|`handle_event("archive", ...)`|
      assert text_at(File.read!(@dead), diagnostic.primary) == "def"
    end

    # `DeadHandlerLive` never handles "typo".
    defp with_markup(markup) do
      source =
        @dead |> File.read!() |> String.replace("'<button", "'" <> markup <> "<button")

      for diagnostic <- analyze(UnusedEventHandler, [{@dead, source}]) do
        [_, event] = Regex.run(~r/handle_event\("(\w+)"/, diagnostic.message)
        event
      end
    end

    test "a known name keeps the world closed" do
      for markup <- [
            ~S|<b phx-click={"typo"} />|,
            ~S|<b phx-click="typo" phx-target="#other" />|,
            ~S|<b phx-click={JS.push("typo", @opts)} />|,
            ~S|<b phx-mounted={@command} />|,
            ~S|<b data-cancel={JS.push("typo")} />|
          ] do
        assert with_markup(markup) == ["archive"], markup
      end
    end

    test "near miss: a possible use anywhere spares the handler" do
      for markup <- [
            ~S|<b phx-mounted={JS.push("archive")} />|,
            ~S|<b phx-disconnected={JS.push("archive")} />|,
            ~S|<b data-cancel={JS.push("archive")} />|,
            ~S|<.modal on_cancel={JS.push("archive")} />|,
            ~S|<.modal on_cancel={close("archive")} />|,
            ~S|<b phx-click="archive" phx-target="#other" />|,
            ~S|<b phx-click={JS.push("archive", @opts)} />|,
            ~S|<form id="f" phx-change="used" phx-auto-recover="archive" />|
          ] do
        assert with_markup(markup) == [], markup
      end
    end

    test "a dynamic push in any attribute turns the check off" do
      assert with_markup("<.modal on_cancel={JS.push(@event)} />") == []
    end

    test "near miss: an event name used as a string elsewhere is never reported" do
      diagnostics = analyze(UnusedEventHandler, fixture(@dead))
      refute Enum.any?(diagnostics, &(&1.message =~ "referenced"))
    end

    test "reports nothing when any emitter in the project is dynamic" do
      assert [] = analyze(UnusedEventHandler, fixture(@dead) ++ fixture(@events))
    end

    test "near miss: a literal push from a hook helper class exempts its event name" do
      js = [js_paths: ["test/support/fixtures/assets/helper_push_js"]]
      assert [] = analyze(UnusedEventHandler, fixture(@dead), [], js)
    end

    test "reports nothing when a hook helper class pushes a dynamic event" do
      js = [js_paths: ["test/support/fixtures/assets/dynamic_push_js"]]
      assert [] = analyze(UnusedEventHandler, fixture(@dead), [], js)
    end
  end
end
