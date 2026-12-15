defmodule Soundcheck.Rules.Helpers do
  @moduledoc false
  # Queries several checks share. Checks alias this module and call
  # `Helpers.clauses/3` and friends by their qualified name.

  alias Soundcheck.Analysis.Suggest
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.NameFilter

  @doc "The LiveViews and LiveComponents among `graph`'s modules."
  @spec live_entries(Graph.t()) :: [Soundcheck.Elixir.ModuleIndex.Entry.t()]
  def live_entries(graph),
    do: Enum.filter(graph.modules, &(&1.kind in [:live_view, :live_component]))

  @doc "The clauses `entry` defines for `fun/arity`."
  @spec clauses(Soundcheck.Elixir.ModuleIndex.Entry.t(), atom(), arity()) :: [map()]
  def clauses(entry, fun, arity), do: Map.get(entry.functions, {fun, arity}, [])

  @doc "The aliases in scope in `module`, or none when the graph lacks it."
  @spec aliases_of(Graph.t(), module()) :: map()
  def aliases_of(graph, module) do
    case Graph.module(graph, module) do
      nil -> %{}
      entry -> entry.aliases
    end
  end

  @doc """
  The project's own modules that are neither LiveViews, components, nor
  routers, such as contexts. `context_call?/4` takes the result.
  """
  @spec context_modules(Graph.t()) :: MapSet.t(module())
  def context_modules(graph),
    do:
      for(%{kind: :other, name: name} <- graph.modules, name != nil, into: MapSet.new(), do: name)

  @doc "Whether `module.fun` is a call into one of `contexts` whose name matches `patterns`."
  @spec context_call?(MapSet.t(module()), module(), atom(), [term()]) :: boolean()
  def context_call?(contexts, module, fun, patterns),
    do:
      MapSet.member?(contexts, module) and
        NameFilter.matches_any?("#{inspect(module)}.#{fun}", patterns)

  @doc "Whether `element` renders a form: its tag is among `params[:form_tags]`."
  @spec form?(Soundcheck.Heex.Node.Element.t(), keyword()) :: boolean()
  def form?(element, params), do: element.tag in Keyword.fetch!(params, :form_tags)

  @doc "Whether `element` carries an attribute `name`."
  @spec attr?(Soundcheck.Heex.Node.Element.t(), String.t() | atom()) :: boolean()
  def attr?(element, name), do: Enum.any?(element.attrs, &(&1.name == name))

  @doc "The value of `element`'s first attribute `name` that has one, or nil. Skips bare attributes."
  @spec attr_value(Soundcheck.Heex.Node.Element.t(), String.t()) :: term()
  def attr_value(element, name),
    do: Enum.find_value(element.attrs, &(&1.name == name && &1.value))

  @doc """
  Whether a mount analysis is verifiable: `handle_params/3` (`params`) may
  set any key, and unreadable `on_mount` hooks may set unknown ones.
  """
  @spec mount_resolution(Soundcheck.Analysis.Assigns.Result.t(), boolean()) ::
          Diagnostic.resolution()
  def mount_resolution(params, hooks_known?) do
    cond do
      params.open? -> {:unverifiable, :open_handle_params}
      not hooks_known? -> {:unverifiable, :unreadable_on_mount}
      true -> :resolved
    end
  end

  @doc "A \"Did you mean\" hint naming the entry of `known` closest to `name`, or nil."
  @spec did_you_mean(String.t(), [String.t()]) :: String.t() | nil
  def did_you_mean(name, known) do
    if closest = Suggest.closest(name, known), do: "Did you mean \"#{closest}\"?"
  end
end
