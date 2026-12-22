defmodule Soundcheck.Rules.Events.UnhandledEvent do
  use Soundcheck.Rule,
    id: "SC0101",
    name: "UnhandledEvent",
    base_priority: :high,
    category: :warning,
    confidence: :high,
    tier: :semantic,
    needs: [:routes, :render_index, :js_helpers],
    default: true,
    summary:
      "Template events (`phx-*`, `JS.push`) with no `handle_event/3` clause in the receiving LiveView or LiveComponent",
    param_defaults: [ignore_events: []],
    explanations: [
      check: """
      Flags template events that no `handle_event/3` clause in the receiving
      LiveView or LiveComponent accepts. LiveView crashes the process when
      such an event arrives.

      Before:

          <button phx-click="sav">Save</button>

          def handle_event("save", params, socket), do: ...

      After:

          <button phx-click="save">Save</button>

      The check follows LiveView's routing. Without `phx-target`, an event
      goes to the LiveView that renders the element, also from inside a
      LiveComponent or a function component (every LiveView that renders
      the component must handle it). With `phx-target={@myself}`, it goes
      to the LiveComponent that renders the element. `JS.push` events and
      their `target:` option follow the same rules.

      `phx-mounted`, `phx-connected`, and `phx-remove` on HTML elements count
      when they hold a `JS.push`. So does `phx-auto-recover` on a form with
      an `id` and `phx-change`, the only forms LiveView recovers. A `JS.push`
      in another component attribute counts once soundcheck can follow it to
      an event attribute.

      A finding is unverifiable, and appears only in strict mode, when the
      event name or target is dynamic, the target is a CSS selector, the
      template has no known render path, or the receiver attaches handlers
      with `attach_hook/4`, directly or in a project function it calls
      (calls through `apply/3` are not followed). The message suggests
      the closest handled event within a few edits.

      A shared component may render an event only for some of its callers.
      When the event sits inside conditions soundcheck cannot evaluate
      (`:if={@actor.type != :service_account}`) and another receiver
      handles it, the finding is unverifiable (`guarded`): the condition
      may keep the event from rendering where it is unhandled. To have
      soundcheck verify such a component, guard the event with a boolean
      attr the callers pass as a literal:

          attr :show_admin_actions, :boolean, default: false

          <button :if={@show_admin_actions} phx-click="promote">Promote</button>

          <.member_panel show_admin_actions={true} />

      A call site that passes `false`, or omits the attr, rules the event
      out for its LiveView.
      """,
      params: [
        ignore_events: "Event names to skip: binaries or regexes.",
        strict: "Report unverifiable findings too."
      ]
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Analysis.Events
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Links
  alias Soundcheck.NameFilter
  alias Soundcheck.Rules.Helpers

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, links, params) do
    index = %{render: Links.render_index(links), route_hooks: Links.route_hooks(links)}
    ignore = Keyword.fetch!(params, :ignore_events)

    for site <- Events.sites(graph, links),
        not ignored?(site, ignore),
        diagnostic <- check(graph, site, index),
        do: diagnostic
  end

  defp ignored?({:ok, _template, %{event: {:literal, event}}}, ignore),
    do: NameFilter.matches_any?(event, ignore)

  defp ignored?(_expanded, _ignore), do: false

  defp check(graph, {:unverifiable, template, emitter, reason}, _index),
    do: [unverifiable(graph, template, emitter, reason)]

  defp check(graph, {:ok, template, emitter}, index) do
    case Events.receiver_reach(template, emitter, index.render) do
      {:ok, reach} -> resolved(graph, template, emitter, reach, index.route_hooks)
      {:unverifiable, reason} -> [unverifiable(graph, template, emitter, reason)]
    end
  end

  defp resolved(graph, template, %{event: {:literal, event}} = emitter, reach, route_hooks) do
    receivers = reach |> Map.keys() |> Enum.sort()

    case Events.check_handled(receivers, event, route_hooks) do
      :handled ->
        []

      {:missing, missing} ->
        resolution = if guarded?(reach, missing), do: {:unverifiable, :guarded}, else: :resolved
        [diagnostic(graph, template, emitter, missing, resolution)]

      {:unverifiable, reason} ->
        [unverifiable(graph, template, emitter, reason)]
    end
  end

  # Another receiver handles the event. If every path to a missing handler
  # has an unknown guard, the button may never render there.
  defp guarded?(reach, missing),
    do:
      map_size(reach) > length(missing) and
        Enum.all?(missing, fn {module, _set} -> reach[module] end)

  defp diagnostic(graph, template, %{event: {:literal, event}} = emitter, missing, resolution) do
    modules = Enum.map_join(missing, " and ", fn {module, _set} -> "`#{inspect(module)}`" end)
    known = for {_module, set} <- missing, {:literal, handled} <- set.patterns, do: handled

    Diagnostic.new(
      __MODULE__,
      emitter.span,
      "`#{emitter.via}=\"#{event}\"` has no matching `handle_event/3` clause in #{modules}.",
      suggestion: Helpers.did_you_mean(event, known),
      anchor: Anchors.for_template(graph, template, emitter.span),
      resolution: resolution
    )
  end

  defp unverifiable(graph, template, emitter, reason) do
    event =
      case emitter.event do
        {:literal, event} -> "\"#{event}\""
        _dynamic_or_forwarded -> "(dynamic)"
      end

    Diagnostic.new(
      __MODULE__,
      emitter.span,
      "Cannot verify that `#{emitter.via}=#{event}` is handled (#{reason}).",
      anchor: Anchors.for_template(graph, template, emitter.span),
      resolution: {:unverifiable, reason}
    )
  end
end
