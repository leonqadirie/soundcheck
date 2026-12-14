defmodule Soundcheck.Runner do
  @moduledoc false
  # Runs soundcheck outside Credo, for `mix soundcheck`.
  #
  # It parses the project's Elixir sources, builds the graph, and runs the
  # selected checks with their default parameters. Unverifiable findings are
  # kept only in strict mode. Findings come back sorted by location.

  alias Soundcheck.Baseline
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.Link
  alias Soundcheck.Rule

  defmodule Result do
    @moduledoc false
    # One run's findings, sorted by location, the graph's size, the
    # source files that did not parse, and the template and JavaScript
    # files that could not be read.
    @enforce_keys [:diagnostics, :graph, :unparsable, :unreadable]
    defstruct [:diagnostics, :graph, :unparsable, :unreadable]

    @type t :: %__MODULE__{
            diagnostics: [Soundcheck.Diagnostic.t()],
            graph: Soundcheck.Graph.summary(),
            unparsable: [Path.t()],
            unreadable: [Path.t()]
          }
  end

  @type result :: Result.t()

  @doc """
  Options:

    * `:paths` - globs of Elixir sources (default
      `Soundcheck.Graph.Input.default_globs/0`)
    * `:js_paths` - JavaScript directories (default: `Soundcheck.Graph.build/2`'s)
    * `:checks` - check modules to run (default `Soundcheck.Checks.defaults/0`)
    * `:check_params` - a map from check module to params that override its
      defaults (default `%{}`)
    * `:strict` - keep unverifiable findings (default `false`)
    * `:baseline` - a baseline file whose findings are dropped, or `nil`
      (default `Soundcheck.Baseline.default_path/0`)
  """
  @spec run(keyword()) :: result()
  def run(opts \\ []) do
    {graph_opts, opts} = Keyword.split(opts, [:js_paths])

    opts =
      Keyword.validate!(opts,
        paths: Input.default_globs(),
        checks: Soundcheck.Checks.defaults(),
        check_params: %{},
        strict: false,
        baseline: Baseline.default_path()
      )

    {inputs, unparsable} = Input.load(Keyword.fetch!(opts, :paths))
    checks = Keyword.fetch!(opts, :checks)
    graph = inputs |> Graph.build(graph_opts) |> Link.link(Rule.needs(checks))
    strict? = Keyword.fetch!(opts, :strict)
    overrides = Keyword.fetch!(opts, :check_params)

    diagnostics =
      for check <- checks,
          params = check_params(check, Map.get(overrides, check, []), strict?),
          diagnostic <- Rule.run(check, graph, params) do
        diagnostic
      end

    %Result{
      diagnostics:
        diagnostics
        |> Rule.drop_silenced(baseline(Keyword.fetch!(opts, :baseline)))
        |> Enum.sort_by(&{&1.primary.file, &1.primary.start, &1.id}),
      graph: Graph.summary(graph),
      unparsable: unparsable,
      unreadable: graph.unreadable
    }
  end

  @doc """
  Returns the `:paths` globs in `opts` that match no file and the
  `:js_paths` directories that hold no readable JavaScript file, in that
  order.
  The defaults are not checked: a project may have no JavaScript.
  """
  @spec unmatched(keyword()) :: [{:paths | :js_paths, String.t()}]
  def unmatched(opts) do
    for(glob <- Keyword.get(opts, :paths, []), Path.wildcard(glob) == [], do: {:paths, glob}) ++
      for dir <- Keyword.get(opts, :js_paths, []),
          not Enum.any?(Graph.js_files(dir), &File.regular?/1),
          do: {:js_paths, dir}
  end

  # Defaults, then the project's params, then `--strict` on top.
  defp check_params(check, overrides, strict?) do
    check.param_defaults()
    |> Keyword.merge(overrides)
    |> Keyword.update(:strict, strict?, &(&1 or strict?))
  end

  defp baseline(nil), do: MapSet.new()
  defp baseline(path), do: Baseline.load(path)
end
