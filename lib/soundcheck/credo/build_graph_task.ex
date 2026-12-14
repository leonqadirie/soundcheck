defmodule Soundcheck.Credo.BuildGraphTask do
  @moduledoc false
  # Build from Credo's parsed files before concurrent checks start. Exclude
  # tests by default: a view in `test/support` could otherwise count as a
  # receiver for a shared component's events. A check's `excluded_paths`
  # only hides reports and cannot prevent that.

  use Credo.Execution.Task

  alias Credo.Execution
  alias Credo.SourceFile
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Input
  alias Soundcheck.PathFilter

  @impl true
  def call(exec, opts) do
    plugin = Keyword.fetch!(opts, :plugin)

    excluded_paths =
      case Execution.get_plugin_param(exec, plugin, :graph_excluded_paths) do
        nil -> PathFilter.default_excluded_paths()
        paths -> paths
      end

    graph_opts =
      case Execution.get_plugin_param(exec, plugin, :js_paths) do
        nil -> []
        js_paths -> [js_paths: js_paths]
      end

    graph =
      exec
      |> Execution.get_source_files()
      |> inputs(excluded_paths)
      |> Graph.Current.prepare(graph_opts)

    Execution.put_assign(exec, "soundcheck.graph", Graph.summary(graph))
  end

  @doc """
  Streams the graph inputs among Credo's `source_files`: those that parsed
  and lie outside `excluded_paths` (see `Soundcheck.PathFilter.excluded?/2`).
  The stream reads a file's source and AST from Credo's cache when the
  graph build reaches that file, so the run never holds every file's copy
  at once.
  """
  @spec inputs(Enumerable.t(SourceFile.t()), [Regex.t() | String.t()]) ::
          Enumerable.t(Input.t())
  def inputs(source_files, excluded_paths) do
    source_files
    |> Stream.filter(fn
      %SourceFile{status: :valid, filename: filename} ->
        not PathFilter.excluded?(filename, excluded_paths)

      _source_file ->
        false
    end)
    |> Stream.map(fn %SourceFile{filename: filename} = source_file ->
      %Input{
        file: filename,
        source: SourceFile.source(source_file),
        ast: SourceFile.ast(source_file)
      }
    end)
  end
end
