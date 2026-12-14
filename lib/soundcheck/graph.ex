defmodule Soundcheck.Graph do
  @moduledoc false
  # The per-run model of a LiveView project that rules query.
  #
  # `build/2` collects the per-file front-end facts: indexed modules, every
  # template (`~H` sigils and `.heex` files), and JavaScript hook facts.
  # `Soundcheck.Graph.Link` then adds the links between files that rules
  # share, such as live routes and the render index. It adds only the links
  # the run's checks declare in `needs:`, so a run of syntactic checks never
  # reads compiled modules for them.
  #
  # A link field holds `:not_linked` until `Soundcheck.Graph.Link` fills it,
  # and its accessor raises on that value: a check that reads a link it did
  # not declare fails its first test. The accessor also raises on a
  # `Soundcheck.Graph.StoredLink`, the form a link has before
  # `Soundcheck.Graph.Link.resolve/2`.
  #
  # `Soundcheck.Graph.Current` holds the run's graph.

  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.StoredLink
  alias Soundcheck.Heex.Parser
  alias Soundcheck.Heex.Template
  alias Soundcheck.JS.Extractor

  @links [:live_modules, :routes, :render_index, :js_helpers, :live_hosts]

  # `modules_by_name`, `templates_by_owner`, and `templates_by_module`
  # index `modules` and `templates` for `module/2`, `templates_of/3`, and
  # `templates_of/2`, which checks call inside loops over every module.
  # `unreadable` lists the template and JavaScript files the build found
  # but could not read, so callers can warn that the graph lacks them.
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
          routes: [route()] | :not_linked,
          render_index: render_index() | :not_linked,
          js_helpers: MapSet.t({atom(), arity()}) | :not_linked,
          live_hosts: live_hosts() | :not_linked
        }

  # The graph layer sits below the Beam and analysis layers that produce
  # these links, so it names their structs without their types.
  @typedoc "A live route, a `Soundcheck.Beam.Introspect.Route`."
  @type route :: struct()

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
      |> parallel_map(&ModuleIndex.modules(&1.ast, &1.source, &1.file))
      |> Enum.concat()

    {heex, unreadable_heex} = heex_templates(modules)
    templates = Enum.flat_map(modules, & &1.templates) ++ heex
    {js, unreadable_js} = js_facts(Keyword.fetch!(opts, :js_paths))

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

  # The first entry wins when two modules share a name, as `Enum.find/2`
  # did before the index existed.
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
  def routes(%__MODULE__{} = graph), do: linked!(graph, :routes)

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

  # ── .heex files ──
  #
  # `embed_templates "pattern"` embeds `<root>/pattern.heex`, where the root
  # is the calling file's directory or the `:root` option relative to it,
  # and names each function after the file's basename without extensions,
  # plus the `:suffix` option. A LiveView without `render/1` renders
  # `<dir>/<underscored last segment>.html.heex`.

  # Two modules can embed one file, and each renders it against its own
  # assigns and handlers. The graph parses the file once and keeps one
  # template per distinct owner, in the order the modules list the file.
  defp heex_templates(modules) do
    listings = modules |> Enum.flat_map(&heex_files/1) |> Enum.uniq()

    owners =
      Enum.group_by(listings, fn {file, _owner} -> file end, fn {_file, owner} -> owner end)

    listings
    |> Enum.map(fn {file, _owner} -> file end)
    |> Enum.uniq()
    |> parallel_map(fn file ->
      with_source(file, fn source ->
        template = Parser.parse(source, file: file)
        Enum.map(owners[file], &%{template | owner: &1})
      end)
    end)
    |> split_unreadable()
  end

  defp heex_files(%ModuleIndex.Entry{name: nil}), do: []

  defp heex_files(%ModuleIndex.Entry{} = module) do
    dir = Path.dirname(module.file)

    embedded =
      for %ModuleIndex.EmbedTemplates{pattern: pattern, root: root, suffix: suffix} <-
            module.embed_templates,
          file <- Path.wildcard(Path.join(embed_root(dir, root), pattern <> ".heex")),
          do: {file, {module.name, function_name(file, suffix)}}

    embedded ++ colocated(module, dir)
  end

  # Template paths keep the form of the module's path: relative to the
  # current directory when the module's is.
  defp embed_root(dir, nil), do: dir

  defp embed_root(dir, root) do
    expanded = Path.expand(root, dir)
    if Path.type(dir) == :absolute, do: expanded, else: Path.relative_to_cwd(expanded)
  end

  defp colocated(%ModuleIndex.Entry{kind: :live_view} = module, dir) do
    name = colocated_filename(module.name)

    # Listing the directory keeps a broken symlink, which `File.regular?/1`
    # would drop, so the build reports it as unreadable.
    with false <- Map.has_key?(module.functions, {:render, 1}),
         {:ok, names} <- File.ls(dir),
         true <- name in names do
      [{Path.join(dir, name), {module.name, :render}}]
    else
      _absent -> []
    end
  end

  defp colocated(_module, _dir), do: []

  defp colocated_filename(module_name) do
    [last | _] = module_name |> Module.split() |> Enum.reverse()
    Macro.underscore(last) <> ".html.heex"
  end

  # The function an embedded template defines, named as
  # `Phoenix.Component.embed_templates/2` names it: the file's basename
  # without extensions, plus the suffix. Compiling the project creates the
  # same atom, and their number is bounded by the template files on disk.
  defp function_name(file, suffix) do
    name = file |> Path.basename() |> Path.rootname() |> Path.rootname()
    # reach:disable-next-line unsafe_atom_creation
    String.to_atom(name <> suffix)
  end

  # ── JavaScript ──

  # Overlapping `js_paths` (`assets/js` next to `assets/js/hooks`) list a
  # file once per path, so the graph keeps the first listing of each file.
  defp js_facts(paths) do
    paths
    |> Enum.flat_map(&js_files/1)
    |> Enum.uniq_by(&Path.expand/1)
    |> parallel_map(&js_file_facts/1)
    |> split_unreadable()
  end

  @doc """
  Lists the JavaScript sources under `root` that a graph reads. Skips
  `node_modules` and `vendor` directories inside `root`, but not the ones
  above it, so an explicitly listed root such as `assets/vendor/hooks` is
  still scanned.
  """
  @spec js_files(Path.t()) :: [Path.t()]
  def js_files(root) do
    expanded_root = Path.expand(root)

    root
    |> Path.join("**/*.{js,ts,mjs}")
    |> Path.wildcard()
    |> Enum.reject(fn file ->
      file
      |> Path.expand()
      |> Path.relative_to(expanded_root)
      |> Path.dirname()
      |> Path.split()
      |> Enum.any?(&(&1 in ["node_modules", "vendor"]))
    end)
  end

  defp js_file_facts(file), do: with_source(file, &[Extractor.extract(&1, file: file)])

  # Returns `{:ok, fun.(source)}`, where `fun` returns a list, or
  # `{:unreadable, file}` when `file` cannot be read (a broken symlink, a
  # directory named `x.js`), so one unreadable file does not abort the
  # whole graph build.
  defp with_source(file, fun) do
    case File.read(file) do
      {:ok, source} -> {:ok, fun.(source)}
      {:error, _reason} -> {:unreadable, file}
    end
  end

  # Concatenates the lists `with_source/2` read, and lists the files it
  # could not read, both in input order.
  defp split_unreadable(results) do
    read = for {:ok, items} <- results, item <- items, do: item
    unreadable = for {:unreadable, file} <- results, do: file
    {read, unreadable}
  end

  # Maps `fun` over `items` in one task each, in input order. A front end
  # reads one file at a time, so the files parse in parallel.
  defp parallel_map(items, fun) do
    items
    |> Task.async_stream(fun, ordered: true, timeout: :infinity)
    |> Enum.map(fn {:ok, result} -> result end)
  end
end
