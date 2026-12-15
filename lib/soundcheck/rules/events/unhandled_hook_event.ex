defmodule Soundcheck.Rules.Events.UnhandledHookEvent do
  use Soundcheck.Rule,
    id: "SC0103",
    name: "UnhandledHookEvent",
    base_priority: :high,
    category: :warning,
    confidence: :medium,
    tier: :semantic,
    needs: [:routes, :render_index],
    default: false,
    summary:
      "`pushEvent`/`pushEventTo` calls in hooks that the receiving LiveView does not handle",
    explanations: [
      check: """
      Flags events a JavaScript hook pushes that the receiving LiveView or
      LiveComponent does not handle. LiveView crashes the process when such
      an event arrives.

      Before:

          // assets/js/app.js
          Hooks.Chart = {mounted() { this.pushEvent("zoom", {}) }}

          <div id="chart" phx-hook="Chart">   <!-- in StatsLive, no "zoom" clause -->

      After:

          def handle_event("zoom", params, socket), do: ...

      `this.pushEvent` goes to the LiveView that renders the hook's element,
      also from inside a LiveComponent. `this.pushEventTo(this.el, ...)`
      goes to the LiveComponent or LiveView whose own render contains the
      element. The finding anchors at the `phx-hook` attribute, because
      Credo reports only in Elixir files.

      Pushes with dynamic event names or targets, selector targets, and
      hooks soundcheck cannot resolve to an object literal are skipped or
      unverifiable.
      """,
      params: [
        strict: "Report unverifiable findings too."
      ]
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Analysis.Events
  alias Soundcheck.Analysis.Hooks
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Links

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, links, _params) do
    index = %{
      render: Links.render_index(links),
      route_hooks: Links.route_hooks(links)
    }

    diagnostics =
      for {:ok, usage, %{event: {:literal, event}} = emitter} <- Hooks.push_emitters(graph),
          diagnostic <- check(graph, usage, emitter, event, index),
          do: diagnostic

    Enum.uniq_by(diagnostics, &{&1.anchor, &1.message})
  end

  defp check(graph, usage, emitter, event, index) do
    with {:ok, receivers} <- Events.receivers(usage.template, emitter, index.render),
         {:missing, missing} <- Events.check_handled(receivers, event, index.route_hooks) do
      [diagnostic(graph, usage, emitter, event, missing, :resolved)]
    else
      :handled ->
        []

      {:unverifiable, reason} ->
        [diagnostic(graph, usage, emitter, event, [], {:unverifiable, reason})]
    end
  end

  defp diagnostic(graph, usage, emitter, event, missing, resolution) do
    receivers =
      case missing do
        [] ->
          "its receiver"

        _modules ->
          Enum.map_join(missing, " and ", fn {module, _set} -> "`#{inspect(module)}`" end)
      end

    Diagnostic.new(
      __MODULE__,
      emitter.span,
      "Hook `#{usage.name}` calls `#{emitter.via}(\"#{event}\")` in #{emitter.span.file}, " <>
        "but #{receivers} has no matching `handle_event/3` clause.",
      anchor: Anchors.for_template(graph, usage.template, usage.span),
      related: [{usage.span, "the hook is attached here"}],
      resolution: resolution
    )
  end
end
