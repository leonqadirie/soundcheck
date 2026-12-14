defmodule Soundcheck.Analysis.HooksTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Analysis.Hooks
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Parser
  alias Soundcheck.JS.Extractor

  test "push_emitters/1 keeps dynamic pushes, unresolved usages and both source locations" do
    template = Parser.parse(~S|<div phx-hook="Chart"/><div phx-hook="Unknown"/>|)

    facts =
      Extractor.extract(
        """
        const Hooks = {Chart: {mounted() { this.pushEventTo(this.el, event, {}) }}}
        new LiveSocket("/live", Socket, {hooks: Hooks})
        """,
        file: "app.js"
      )

    graph = %Graph{templates: [template], js: [facts]}
    [chart, unknown] = Hooks.usages(graph)
    [push] = facts.pushes

    assert [{:ok, ^chart, emitter}, {:unresolved, ^unknown}] =
             Enum.to_list(Hooks.push_emitters(graph))

    assert emitter.event == :dynamic
    assert emitter.via == "pushEventTo"
    assert emitter.target == :self_el
    assert emitter.span == push.span
  end
end
