defmodule Soundcheck.Graph do
  @moduledoc false
  # Build source facts first. Graph.Link adds only the links checks request
  # so source-only runs need no compiled project. Reject missing and stored
  # links on access: neither represents an empty result.

  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.JS
  alias Soundcheck.Graph.Load
  alias Soundcheck.Graph.StoredLink
  alias Soundcheck.Graph.Templates
  alias Soundcheck.Heex.Template
  alias Soundcheck.JS.Extractor

  @links [:live_modules, :routes, :render_index, :js_helpers, :live_hosts]

  # Index modules and templates because checks look them up inside loops.
  # Keep unreadable paths so callers can distinguish missing input from an
  # empty file.
  defstruct modules: [],
            templates: [],
            js: [],
            unreadable: [],
            modules_by_name: %{},
            templates_by_owner: %{},
            templates_by_module: %{},
            live_modules: :not_linked,
            routes: :not_linked,
            render_index: :not_linked,
            js_helpers: :not_linked,
            live_hosts: :not_linked

  @type t :: %__MODULE__{
          modules: [ModuleIndex.Entry.t()],
          templates: [Template.t()],
          js: [Extractor.Facts.t()],
          unreadable: [Path.t()],
          modules_by_name: %{module() => ModuleIndex.Entry.t()},
          templates_by_owner: %{{module(), atom()} => [Template.t()]},
          templates_by_module: %{module() => [Template.t()]},
          live_modules: [{ModuleIndex.Entry.t(), :view | :component}] | :not_linked,
          routes: %{routes: [route()], hooks: route_hooks()} | :not_linked,
          render_index: render_index() | :not_linked,
          js_helpers: MapSet.t({atom(), arity()}) | :not_linked,
          live_hosts: live_hosts() | :not_linked
        }

  # The graph layer sits below the Beam and analysis layers that produce
  # these links, so it names their structs without their types.
  @typedoc "A live route, a `Soundcheck.Beam.Introspect.Route`."
  @type route :: struct()

  @typedoc "A `Soundcheck.Analysis.MountHooks.RouteHooks`."
  @type route_hooks :: struct()

  @typedoc "A `Soundcheck.Analysis.Components.Index`."
  @type render_index :: struct()

  @typedoc "A `Soundcheck.Analysis.LiveHosts`."
  @type live_hosts :: struct()

  @typedoc "A link between files that `Soundcheck.Graph.Link` adds on demand."
  @type link :: :live_modules | :routes | :render_index | :js_helpers | :live_hosts

  @type input :: Input.t()

  @typedoc "The graph's module, template, and JavaScript file counts."
  @type summary :: %{
          modules: non_neg_integer(),
          templates: non_neg_integer(),
          js_files: non_neg_integer()
        }

  @default_js_paths ["assets/js"]

  @doc "Returns every link a check can declare in `needs:`."
  @spec links() :: [link()]
  def links, do: @links

  @doc "Counts the graph's modules, templates, and JavaScript files."
  @spec summary(t()) :: summary()
  def summary(%__MODULE__{} = graph),
    do: %{
      modules: length(graph.modules),
      templates: length(graph.templates),
      js_files: length(graph.js)
    }

  @doc """
  Builds a graph from parsed Elixir sources.

  Options:

    * `:js_paths` - directories scanned for `.js`/`.ts` hook sources
      (default `["assets/js"]`)
  """
  @spec build(Enumerable.t(Input.t()), keyword()) :: t()
  def build(inputs, opts \\ []) do
    opts = Keyword.validate!(opts, js_paths: @default_js_paths)

    modules =
      inputs
      |> Load.parallel_map(&ModuleIndex.modules(&1.ast, &1.source, &1.file))
      |> Enum.concat()

    {heex, unreadable_heex} = Templates.load(modules)
    templates = Enum.flat_map(modules, & &1.templates) ++ heex
    {js, unreadable_js} = JS.load(Keyword.fetch!(opts, :js_paths))

    %__MODULE__{
      modules: modules,
      templates: templates,
      js: js,
      unreadable: unreadable_heex ++ unreadable_js,
      modules_by_name: index_modules(modules),
      templates_by_owner: Enum.group_by(templates, & &1.owner),
      templates_by_module: index_templates_by_module(templates)
    }
  end

  # Keep the first definition when modules share a name.
  defp index_modules(modules) do
    Enum.reduce(modules, %{}, fn
      %ModuleIndex.Entry{name: nil}, acc -> acc
      %ModuleIndex.Entry{name: name} = entry, acc -> Map.put_new(acc, name, entry)
    end)
  end

  defp index_templates_by_module(templates) do
    templates
    |> Enum.filter(&match?(%Template{owner: {_module, _fun}}, &1))
    |> Enum.group_by(fn %Template{owner: {module, _fun}} -> module end)
  end

  @doc "Returns the indexed module named `name`, or `nil`."
  @spec module(t(), module()) :: ModuleIndex.Entry.t() | nil
  def module(%__MODULE__{modules_by_name: modules}, name), do: Map.get(modules, name)

  @doc "Returns `{entry, clause}` for every function clause of every indexed module."
  @spec clauses(t()) :: [{ModuleIndex.Entry.t(), ModuleIndex.Clause.t()}]
  def clauses(%__MODULE__{modules: modules}),
    do: for(entry <- modules, clause <- ModuleIndex.clauses(entry), do: {entry, clause})

  @doc "Returns the templates whose owner is `{module, fun}`."
  @spec templates_of(t(), module(), atom()) :: [Template.t()]
  def templates_of(%__MODULE__{templates_by_owner: templates}, module, fun),
    do: Map.get(templates, {module, fun}, [])

  @doc """
  Returns `{entry, kind}` for every indexed module whose compiled form is a
  LiveView (`:view`) or LiveComponent (`:component`). Needs `:live_modules`.
  """
  @spec live_modules(t()) :: [{ModuleIndex.Entry.t(), :view | :component}]
  def live_modules(%__MODULE__{} = graph), do: linked!(graph, :live_modules)

  @doc "Returns the live routes of every router in the graph. Needs `:routes`."
  @spec routes(t()) :: [route()]
  def routes(%__MODULE__{} = graph), do: linked!(graph, :routes).routes

  @doc "Returns live session mount hooks grouped by LiveView. Needs `:routes`."
  @spec route_hooks(t()) :: route_hooks()
  def route_hooks(%__MODULE__{} = graph), do: linked!(graph, :routes).hooks

  @doc """
  Returns the render index: component call sites by callee, and the
  functions that hand each callee their assigns whole. Needs `:render_index`.
  """
  @spec render_index(t()) :: render_index()
  def render_index(%__MODULE__{} = graph), do: linked!(graph, :render_index)

  @doc """
  Returns the `{name, arity}` of every project function that builds `JS`
  commands without `JS.push`. Needs `:js_helpers`.
  """
  @spec js_helpers(t()) :: MapSet.t({atom(), arity()})
  def js_helpers(%__MODULE__{} = graph), do: linked!(graph, :js_helpers)

  @doc """
  Returns the routed LiveViews that can run each LiveView's code. Needs
  `:live_hosts`.
  """
  @spec live_hosts(t()) :: live_hosts()
  def live_hosts(%__MODULE__{} = graph), do: linked!(graph, :live_hosts)

  defp linked!(graph, link) do
    case Map.fetch!(graph, link) do
      :not_linked ->
        raise ArgumentError,
              "the graph has no #{inspect(link)} link; add it to the check's `needs:` option"

      %StoredLink{} ->
        raise ArgumentError,
              "the graph holds the stored form of the #{inspect(link)} link; " <>
                "`Soundcheck.Graph.Link.resolve/2` returns the value checks read"

      value ->
        value
    end
  end

  @doc "Returns the templates any function of `module` renders, in graph order."
  @spec templates_of(t(), module()) :: [Template.t()]
  def templates_of(%__MODULE__{templates_by_module: templates}, module),
    do: Map.get(templates, module, [])
end
