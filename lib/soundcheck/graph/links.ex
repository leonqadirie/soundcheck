defmodule Soundcheck.Graph.Links do
  @moduledoc false
  # Links between files that `Soundcheck.Graph.Linker` resolves on demand
  # from a graph. The graph holds source facts only and never changes
  # after `Soundcheck.Graph.build/2`; a check reads both side by side.
  #
  # Every field holds a resolved value or `:not_linked`. Reject the latter
  # on access: it does not represent an empty result.

  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Graph.LiveHosts
  alias Soundcheck.Graph.RenderIndex
  alias Soundcheck.Graph.RouteHooks
  alias Soundcheck.Route

  @all [:live_modules, :routes, :render_index, :js_helpers, :live_hosts]

  defstruct live_modules: :not_linked,
            routes: :not_linked,
            render_index: :not_linked,
            js_helpers: :not_linked,
            live_hosts: :not_linked

  @type t :: %__MODULE__{
          live_modules: [{ModuleIndex.Entry.t(), :view | :component}] | :not_linked,
          routes: %{routes: [Route.t()], hooks: RouteHooks.t()} | :not_linked,
          render_index: RenderIndex.t() | :not_linked,
          js_helpers: MapSet.t({atom(), arity()}) | :not_linked,
          live_hosts: LiveHosts.t() | :not_linked
        }

  @typedoc "A link a check can declare in `needs:`."
  @type link :: :live_modules | :routes | :render_index | :js_helpers | :live_hosts

  @doc "Returns every link a check can declare in `needs:`."
  @spec all() :: [link()]
  def all, do: @all

  @doc """
  Returns `{entry, kind}` for every indexed module whose compiled form is a
  LiveView (`:view`) or LiveComponent (`:component`). Needs `:live_modules`.
  """
  @spec live_modules(t()) :: [{ModuleIndex.Entry.t(), :view | :component}]
  def live_modules(%__MODULE__{} = links), do: fetch!(links, :live_modules)

  @doc "Returns the live routes of every router in the graph. Needs `:routes`."
  @spec routes(t()) :: [Route.t()]
  def routes(%__MODULE__{} = links), do: fetch!(links, :routes).routes

  @doc "Returns live session mount hooks grouped by LiveView. Needs `:routes`."
  @spec route_hooks(t()) :: RouteHooks.t()
  def route_hooks(%__MODULE__{} = links), do: fetch!(links, :routes).hooks

  @doc """
  Returns the render index: component call sites by callee, and the
  functions that hand each callee their assigns whole. Needs `:render_index`.
  """
  @spec render_index(t()) :: RenderIndex.t()
  def render_index(%__MODULE__{} = links), do: fetch!(links, :render_index)

  @doc """
  Returns the `{name, arity}` of every project function that builds `JS`
  commands without `JS.push`. Needs `:js_helpers`.
  """
  @spec js_helpers(t()) :: MapSet.t({atom(), arity()})
  def js_helpers(%__MODULE__{} = links), do: fetch!(links, :js_helpers)

  @doc """
  Returns the routed LiveViews that can run each LiveView's code. Needs
  `:live_hosts`.
  """
  @spec live_hosts(t()) :: LiveHosts.t()
  def live_hosts(%__MODULE__{} = links), do: fetch!(links, :live_hosts)

  defp fetch!(links, link) do
    case Map.fetch!(links, link) do
      :not_linked ->
        raise ArgumentError,
              "no #{inspect(link)} link; add it to the check's `needs:` option"

      value ->
        value
    end
  end
end
