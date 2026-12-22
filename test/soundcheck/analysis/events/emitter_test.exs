defmodule Soundcheck.Analysis.Events.EmitterTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Analysis.Events.Emitter
  alias Soundcheck.Heex.Parser

  defp emitters(source), do: Emitter.from_template(Parser.parse(source))

  defp emitter(source) do
    [emitter] = emitters(source)
    emitter
  end

  describe "from_template/2 events" do
    test "a JS.push after a JS argument, and through the full alias, names its event" do
      assert %Emitter{event: {:literal, "save"}, via: "JS.push"} =
               emitter(~S|<button phx-click={JS.push(%JS{}, "save")}>x</button>|)

      assert %Emitter{event: {:literal, "save"}, span: %{start: {1, 20}, stop: {1, 44}}} =
               emitter(~S|<button phx-click={Phoenix.LiveView.JS.push("save")}>x</button>|)
    end

    test "a JS.push whose event is not a literal is dynamic" do
      assert %Emitter{event: :dynamic, via: "JS.push"} =
               emitter(~S|<button phx-click={JS.push(@event)}>x</button>|)
    end

    test "an attr read forwards; any other expression is dynamic" do
      assert emitter(~S|<button phx-click={@event}>x</button>|).event == {:forward, :event}
      assert emitter(~S|<button phx-click={event_name(@row)}>x</button>|).event == :dynamic
    end

    test "a literal in braces is a literal event" do
      assert emitter(~S|<button phx-click={"save"}>x</button>|).event == {:literal, "save"}
      assert emitter(~S|<button phx-click={"save-#{@id}"}>x</button>|).event == :dynamic
    end

    test "lifecycle attributes emit only what they push, on HTML elements" do
      for name <- ~w(phx-mounted phx-connected phx-remove) do
        assert %Emitter{event: {:literal, "seen"}, target: :myself} =
                 emitter(~s|<p #{name}={JS.push("seen")} phx-target={@myself} />|)

        for value <- [~S|"seen"|, "{@command}", ~S|{JS.show(to: "#a")}|, "{show()}"] do
          assert emitters("<p #{name}=#{value} />") == [], value
        end

        assert emitters(~s|<.panel #{name}={JS.push("seen")} />|) == []
      end

      assert emitters(~S|<p phx-disconnected={JS.push("lost")} />|) == []
    end

    test "phx-auto-recover emits on a form LiveView recovers" do
      events = fn source ->
        for %{via: via, event: event} <- emitters(source), via != "phx-change", do: event
      end

      for tag <- ~w(form .form),
          {value, event} <- [
            {~S|"restore"|, "restore"},
            {~S|{"restore"}|, "restore"},
            {~S|{JS.push("restore")}|, "restore"}
          ] do
        source = "<#{tag} id=\"f\" phx-change=\"v\" phx-auto-recover=#{value}></#{tag}>"
        assert events.(source) == [{:literal, event}], source
      end

      for source <- [
            ~S|<form id="f" phx-change="v" phx-auto-recover="ignore"></form>|,
            ~S|<form id="f" phx-change="v" phx-auto-recover={"ignore"}></form>|,
            ~S|<form id="f" phx-auto-recover="restore"></form>|,
            ~S|<form phx-change="v" phx-auto-recover="restore"></form>|,
            ~S|<div id="f" phx-change="v" phx-auto-recover="restore"></div>|
          ] do
        assert events.(source) == [], source
      end
    end

    test "an expression that does not parse is dynamic" do
      assert emitter(~S|<button phx-click={broken(}>x</button>|).event == :dynamic
    end

    test "near miss: a bare event attribute emits nothing" do
      assert emitters(~S|<button phx-click>x</button>|) == []
    end
  end

  describe "from_template/2 targets" do
    test "reads phx-target as a selector, @myself, another assign, or dynamic" do
      for {target, expected} <- [
            {~S|phx-target="#modal"|, {:selector, "#modal"}},
            {~S|phx-target={"#modal"}|, {:selector, "#modal"}},
            {~S|phx-target={@myself}|, :myself},
            {~S|phx-target={@panel}|, {:assign, :panel}},
            {~S|phx-target={target_for(@row)}|, :dynamic},
            {~S|phx-target|, :dynamic},
            {"", :none}
          ] do
        assert emitter(~s|<button phx-click="go" #{target}>x</button>|).target == expected
      end
    end

    test "a JS.push target option overrides the element's phx-target" do
      source =
        ~S|<button phx-target="#outer" phx-click={JS.push("go", target: @myself)}>x</button>|

      assert emitter(source).target == :myself
    end

    test "options not written in place leave the target and value unknown" do
      for opts <- ["@opts", "[{:loading, \"x\"} | @opts]", "[target: @myself] ++ @opts"] do
        source = "<button phx-target={@myself} phx-click={JS.push(\"go\", #{opts})}>x</button>"
        assert %Emitter{target: :dynamic, value: :dynamic} = emitter(source), opts
      end
    end

    test "a JS.push without a target option takes the element's phx-target" do
      source =
        ~S|<button phx-target={@myself} phx-click={JS.push("go", value: %{id: 1})}>x</button>|

      assert %Emitter{target: :myself, value: {:%{}, _, [id: 1]}} = emitter(source)
    end
  end
end
