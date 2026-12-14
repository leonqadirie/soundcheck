defmodule Soundcheck.Graph.Linker do
  @moduledoc false
  # The runner builds independent links in parallel. Credo checks request
  # them on demand through Graph.Current.
  #
  # Each link reads the source graph only, never another link, so links
  # compute in any order.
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
  alias Soundcheck.Graph.Links

  @doc "Resolves every link in `needs` for `graph`, computing them in parallel."
  @spec link(Graph.t(), [Links.link()]) :: Links.t()
  def link(%Graph{} = graph, needs) do
    needs
    |> Enum.uniq()
    |> Task.async_stream(&{&1, compute(&1, graph)}, timeout: :infinity)
    |> Enum.reduce(%Links{}, fn {:ok, {link, stored}}, links ->
      resolve_into(links, link, stored, graph)
    end)
  end

  @doc """
  Computes the stored form of `link` for `graph`. The result holds no
  template, module entry, or other term of `graph`.
  """
  @spec compute(Links.link(), Graph.t()) :: term()
  def compute(:live_modules, graph), do: LiveModules.kinds(graph)
  def compute(:render_index, graph), do: Components.render_index(graph)
  def compute(:js_helpers, graph), do: Emitter.js_helpers(graph)
  def compute(:live_hosts, graph), do: LiveHosts.infer(graph)

  def compute(:routes, graph) do
    routes = MountHooks.routes(graph)
    %{routes: routes, hooks: MountHooks.route_hooks(routes)}
  end

  @doc """
  Resolves `stored`, the result of `compute(link, graph)`, against `graph`
  and puts it into `links`.
  """
  @spec resolve_into(Links.t(), Links.link(), term(), Graph.t()) :: Links.t()
  def resolve_into(%Links{} = links, link, stored, %Graph{} = graph),
    do: Map.replace!(links, link, resolve(link, stored, graph))

  @doc "Turns the stored form of `link` into the value checks read."
  @spec resolve(Links.link(), term(), Graph.t()) :: term()
  def resolve(:render_index, index, graph), do: Components.resolve_index(index, graph)
  def resolve(:live_modules, kinds, graph), do: LiveModules.entries(kinds, graph)
  def resolve(:routes, routes, _graph), do: routes
  def resolve(:js_helpers, helpers, _graph), do: helpers
  def resolve(:live_hosts, hosts, _graph), do: hosts
end
