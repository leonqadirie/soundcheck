defmodule Soundcheck.Graph.Current do
  @moduledoc false
  # Credo prepares the graph before checks start. If the task never ran,
  # fall back to the default Mix source globs.
  #
  # Compute links on demand so a slow link blocks only checks that need it.
  # Share the stored form and resolve it against the graph in each reader.

  alias Soundcheck.Graph
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.Link
  alias Soundcheck.Once

  @doc "Returns this run's graph with the links in `needs`."
  @spec get([Graph.link()]) :: Graph.t()
  def get(needs) do
    graph = Once.run_shared({__MODULE__, :graph}, fn -> Graph.build(discover()) end)

    needs
    |> Enum.uniq()
    |> Enum.reduce(graph, fn link, acc ->
      stored = Once.run_shared({__MODULE__, link}, fn -> Link.compute(link, graph) end)
      Map.put(acc, link, Link.resolve(stored, graph))
    end)
  end

  @doc """
  Makes `inputs` this run's graph unless one exists already. `opts` go to
  `Soundcheck.Graph.build/2`.
  """
  @spec prepare(Enumerable.t(Input.t()), keyword()) :: Graph.t()
  def prepare(inputs, opts),
    do: Once.run_shared({__MODULE__, :graph}, fn -> Graph.build(inputs, opts) end)

  defp discover do
    {inputs, _unparsable} = Input.load(Input.default_globs())
    inputs
  end
end
