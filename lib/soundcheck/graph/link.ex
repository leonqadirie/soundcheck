defmodule Soundcheck.Graph.Link do
  @moduledoc false
  # The runner builds independent links in parallel. Credo checks request
  # them on demand through Graph.Current.
  #
  # Both task messages and persistent terms copy referenced data. Store
  # identifiers instead of whole templates and modules, then resolve them in
  # the reader so checks share the graph's original entries.

  alias Soundcheck.Analysis.Components
  alias Soundcheck.Analysis.Events.Emitter
  alias Soundcheck.Analysis.LiveHosts
  alias Soundcheck.Analysis.LiveModules
  alias Soundcheck.Analysis.MountHooks
  alias Soundcheck.Graph
  alias Soundcheck.Graph.StoredLink

  @doc """
  Adds every link in `needs` that `graph` lacks. The links are independent
  of each other, so they compute in parallel.
  """
  @spec link(Graph.t(), [Graph.link()]) :: Graph.t()
  def link(%Graph{} = graph, needs) do
    needs
    |> Enum.uniq()
    |> Enum.filter(&(Map.fetch!(graph, &1) == :not_linked))
    |> Task.async_stream(&compute(&1, graph), timeout: :infinity)
    |> Enum.reduce(graph, fn {:ok, %StoredLink{link: link} = stored}, acc ->
      Map.put(acc, link, resolve(stored, graph))
    end)
  end

  @doc """
  Computes the stored form of `link` for `graph`. The result holds no
  template, module entry, or other term of `graph`.
  """
  @spec compute(Graph.link(), Graph.t()) :: StoredLink.t()
  def compute(link, %Graph{} = graph), do: %StoredLink{link: link, value: stored(link, graph)}

  defp stored(:live_modules, graph), do: LiveModules.kinds(graph)
  defp stored(:render_index, graph), do: Components.render_index(graph)
  defp stored(:js_helpers, graph), do: Emitter.js_helpers(graph)
  defp stored(:live_hosts, graph), do: LiveHosts.infer(graph)

  defp stored(:routes, graph) do
    routes = MountHooks.routes(graph)
    %{routes: routes, hooks: MountHooks.route_hooks(routes)}
  end

  @doc """
  Turns a stored link into the value checks read, given the graph
  `compute/2` read.
  """
  @spec resolve(StoredLink.t(), Graph.t()) :: term()
  def resolve(%StoredLink{link: link, value: value}, %Graph{} = graph),
    do: resolved(link, value, graph)

  defp resolved(:render_index, index, graph), do: Components.resolve_index(index, graph)
  defp resolved(:live_modules, kinds, graph), do: LiveModules.entries(kinds, graph)
  defp resolved(:routes, routes, _graph), do: routes
  defp resolved(:js_helpers, helpers, _graph), do: helpers
  defp resolved(:live_hosts, hosts, _graph), do: hosts
end
