defmodule Soundcheck.Rules.Events.UnusedEventHandler do
  use Soundcheck.Rule,
    id: "SC0102",
    name: "UnusedEventHandler",
    base_priority: :normal,
    category: :design,
    confidence: :medium,
    tier: :semantic,
    needs: [:live_modules, :routes, :render_index, :js_helpers],
    default: false,
    summary: "`handle_event/3` clauses nothing in the project emits",
    param_defaults: [ignore_events: []],
    explanations: [
      check: """
      Flags literal `handle_event/3` clauses that no template, `JS.push`,
      or hook in the project emits to their module: dead code left behind
      after a template change.

      Before:

          <button phx-click="save">Save</button>

          def handle_event("save", params, socket), do: ...
          def handle_event("archive", params, socket), do: ...  # nothing emits it

      After: remove the `"archive"` clause, or wire up its emitter.

      The check needs a closed world to be right, so it reports nothing
      unless every event name in the project is known: one dynamic name
      (`phx-click={@action}`, `JS.push(@event)`), unresolvable hook push, or
      `pushEvent` with a dynamic name anywhere in the project's JavaScript
      turns it off. When the name is known but its receiver is not, as with
      a selector target, no handler of that name is reported. Neither is a
      handler whose event name appears as a string elsewhere in the Elixir
      code or template expressions Soundcheck reads
      (`on_cancel={JS.push("close")}`), or as a literal `pushEvent` name in
      its JavaScript. So an unrelated string can hide a dead handler. By default,
      `graph_excluded_paths` leaves tests out of the analysis, so a matching
      string in a test does not count.
      """,
      params: [
        ignore_events: "Event names to skip: binaries or regexes."
      ]
    ]

  alias Soundcheck.Analysis.Events
  alias Soundcheck.Analysis.Events.Emitter
  alias Soundcheck.Analysis.Handlers
  alias Soundcheck.Analysis.Hooks
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Links
  alias Soundcheck.NameFilter
  alias Soundcheck.Rules.Helpers
  alias Soundcheck.Span

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, links, params) do
    with {:ok, possible} <- possible_events(graph, Links.js_helpers(links)),
         {:ok, reached} <- reached_events(graph, links) do
      unused(
        graph,
        links,
        MapSet.union(reached, possible),
        Keyword.fetch!(params, :ignore_events)
      )
    else
      :open_world -> []
    end
  end

  # Event names in template expressions that no emitter accounts for.
  defp possible_events(graph, js_helpers) do
    Enum.reduce_while(graph.templates, {:ok, MapSet.new()}, fn template, {:ok, acc} ->
      case Emitter.possible_events(template, js_helpers) do
        :dynamic -> {:halt, :open_world}
        events -> {:cont, {:ok, Enum.into(events, acc, &{:any, &1})}}
      end
    end)
  end

  # Every `{module, event}` some emitter reaches, with `:any` for an unknown
  # receiver, or `:open_world` when an event name in the project is unknown.
  defp reached_events(graph, links) do
    render_index = Links.render_index(links)
    # Helper classes can push outside any hook object.
    if Enum.any?(graph.js, fn facts -> Enum.any?(facts.pushes, &(&1.event == :dynamic)) end) do
      :open_world
    else
      with {:ok, reached} <- add_emitters(Events.sites(graph, links), MapSet.new(), render_index) do
        add_emitters(Hooks.push_emitters(graph), reached, render_index)
      end
    end
  end

  defp add_emitters(emitters, reached, render_index) do
    Enum.reduce_while(emitters, {:ok, reached}, fn
      {:ok, source, %{event: {:literal, event}} = emitter}, {:ok, acc} ->
        case Events.receivers(template(source), emitter, render_index) do
          {:ok, modules} -> {:cont, {:ok, Enum.into(modules, acc, &{&1, event})}}
          {:unverifiable, _reason} -> {:cont, {:ok, MapSet.put(acc, {:any, event})}}
        end

      _unresolved, _acc ->
        {:halt, :open_world}
    end)
  end

  defp template(%Hooks.Usage{template: template}), do: template
  defp template(template), do: template

  defp unused(graph, links, reached, ignore) do
    literals = MapSet.union(string_literals(graph), js_push_names(graph))
    route_hooks = Links.route_hooks(links)

    for {entry, _kind} <- Links.live_modules(links),
        {:ok, set} <- [Handlers.handler_set(entry.name, :handle_event, route_hooks)],
        set.closed?,
        {:literal, event} <- set.patterns,
        not MapSet.member?(reached, {entry.name, event}),
        not MapSet.member?(reached, {:any, event}),
        not MapSet.member?(literals, event),
        not NameFilter.matches_any?(event, ignore),
        clause <- clause_for(entry, event) do
      span = Span.new(entry.file, {clause.line, clause.column}, {clause.line, clause.column + 3})

      Diagnostic.new(
        __MODULE__,
        span,
        "`handle_event(\"#{event}\", ...)` in `#{inspect(entry.name)}` has no emitter in the project."
      )
    end
  end

  defp clause_for(entry, event) do
    entry
    |> Helpers.clauses(:handle_event, 3)
    |> Enum.filter(&match?(%{args: [^event | _]}, &1))
    |> Enum.take(1)
  end

  defp js_push_names(graph) do
    for facts <- graph.js,
        %{event: {:literal, event}} <- facts.pushes,
        into: MapSet.new(),
        do: event
  end

  # Binary literals in function bodies anywhere in the project. Handler heads
  # are clause arguments, not bodies, so they do not count.
  defp string_literals(graph) do
    for {_entry, clause} <- Graph.clauses(graph),
        literal when is_binary(literal) <- Macro.prewalker(clause.body),
        into: MapSet.new(),
        do: literal
  end
end
