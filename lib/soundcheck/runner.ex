defmodule Soundcheck.Runner do
  @moduledoc false
  # Executes a `Soundcheck.Plan`. The Mix task owns configuration and exit
  # codes. Return skipped files alongside findings so even an empty report
  # can signal an incomplete run.

  alias Soundcheck.Baseline
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.JS
  alias Soundcheck.Graph.Linker
  alias Soundcheck.Plan
  alias Soundcheck.Reporting
  alias Soundcheck.Rule

  defmodule Result do
    @moduledoc false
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
  Runs `plan`, or the plan `Soundcheck.Plan.new/1` builds from `opts`.
  """
  @spec run(Plan.t() | keyword()) :: result()
  def run(plan_or_opts \\ [])

  def run(opts) when is_list(opts), do: opts |> Plan.new() |> run()

  def run(%Plan{} = plan) do
    {graph, unparsable, unreadable} = load(plan)
    links = Linker.link(graph, plan.needs)

    diagnostics =
      for rule <- plan.rules,
          diagnostic <- Rule.run(rule, graph, links, Map.fetch!(plan.params, rule)) do
        diagnostic
      end

    # One report over every rule's findings loads each file's directives
    # once.
    reported =
      Reporting.report(diagnostics,
        baseline: baseline(plan.baseline),
        excluded_paths:
          Map.new(plan.params, fn {rule, params} -> {rule, params[:excluded_paths]} end)
      )

    %Result{
      diagnostics: Enum.sort_by(reported, &{&1.primary.file, &1.primary.start, &1.id}),
      graph: Graph.summary(graph),
      unparsable: unparsable,
      unreadable: unreadable
    }
  end

  # A function of its own, so that the parsed sources can be collected before
  # the rules run. In `run/1`, a late read of `unreadable` keeps the whole
  # `Input.load/1` result alive and can double garbage collection time.
  defp load(plan) do
    {inputs, unparsable, unreadable} = Input.load(plan.paths || Input.default_globs())
    graph = Graph.build(inputs, graph_opts(plan))
    {graph, unparsable, unreadable ++ graph.unreadable}
  end

  @doc """
  Returns the `paths` globs of `plan` that match no file and the
  `js_paths` directories that hold no readable JavaScript file, in that
  order.
  The defaults are not checked: a project may have no JavaScript.
  """
  @spec unmatched(Plan.t()) :: [{:paths | :js_paths, String.t()}]
  def unmatched(%Plan{} = plan) do
    for(glob <- plan.paths || [], Path.wildcard(glob) == [], do: {:paths, glob}) ++
      for dir <- plan.js_paths || [],
          not Enum.any?(JS.files(dir), &File.regular?/1),
          do: {:js_paths, dir}
  end

  defp graph_opts(%Plan{js_paths: nil}), do: []
  defp graph_opts(%Plan{js_paths: js_paths}), do: [js_paths: js_paths]

  defp baseline(nil), do: MapSet.new()
  defp baseline(path), do: Baseline.load(path)
end
