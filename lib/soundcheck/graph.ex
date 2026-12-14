defmodule Soundcheck.Graph do
  @moduledoc false
  # Hold source facts only. Graph.Linker resolves the links checks request
  # into a separate Graph.Links, so source-only runs need no compiled
  # project and the graph never changes after build/2.

  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.JS
  alias Soundcheck.Graph.Load
  alias Soundcheck.Graph.Templates
  alias Soundcheck.Heex.Template
  alias Soundcheck.JS.Extractor

  # Index modules and templates because checks look them up inside loops.
  # Keep unreadable paths so callers can distinguish missing input from an
  # empty file.
  defstruct modules: [],
            templates: [],
            js: [],
            unreadable: [],
            modules_by_name: %{},
            templates_by_owner: %{},
            templates_by_module: %{}

  @type t :: %__MODULE__{
          modules: [ModuleIndex.Entry.t()],
          templates: [Template.t()],
          js: [Extractor.Facts.t()],
          unreadable: [Path.t()],
          modules_by_name: %{module() => ModuleIndex.Entry.t()},
          templates_by_owner: %{{module(), atom()} => [Template.t()]},
          templates_by_module: %{module() => [Template.t()]}
        }

  @type input :: Input.t()

  @typedoc "The graph's module, template, and JavaScript file counts."
  @type summary :: %{
          modules: non_neg_integer(),
          templates: non_neg_integer(),
          js_files: non_neg_integer()
        }

  @default_js_paths ["assets/js"]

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

  @doc "Returns the templates any function of `module` renders, in graph order."
  @spec templates_of(t(), module()) :: [Template.t()]
  def templates_of(%__MODULE__{templates_by_module: templates}, module),
    do: Map.get(templates, module, [])
end
