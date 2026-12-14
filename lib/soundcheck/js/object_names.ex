defmodule Soundcheck.JS.ObjectNames do
  @moduledoc false

  alias Soundcheck.JS.Extractor
  alias Soundcheck.JS.Extractor.Facts
  alias Soundcheck.JS.Extractor.Object

  # An import can supply more keys once we follow it. A dynamic expression
  # leaves the final set open.
  defstruct names: %{}, open: []

  @type t :: %__MODULE__{
          names: %{String.t() => Extractor.ref()},
          open: [term()]
        }

  @doc """
  Resolves the hook names registered with `LiveSocket` in this file.

  Returns the registered names with their value refs, and the reasons the
  set may be incomplete: `{:import, source, name}` for a registry that
  comes from another module (the graph resolves those), or `:dynamic` for
  forms the extractor cannot follow. A file without `new LiveSocket`
  returns no names and no reasons.
  """
  @spec registry(Facts.t()) :: t()
  def registry(%Facts{} = facts) do
    Enum.reduce(facts.live_sockets, %__MODULE__{}, fn socket, acc ->
      merge(acc, resolve_object_ref(facts, socket.hooks, MapSet.new()))
    end)
  end

  @doc """
  Resolves the keys of the object `ref` points to within this file, following
  bindings, member assignments, `Object.assign`, and spreads. Returns the
  same shape as `registry/1`.
  """
  @spec resolve(Facts.t(), Extractor.ref()) :: t()
  def resolve(%Facts{} = facts, ref), do: resolve_object_ref(facts, ref, MapSet.new())

  defp resolve_object_ref(_facts, nil, _seen), do: %__MODULE__{}

  # LiveSocket options passed as a variable: follow the binding to its object
  # literal and take its `hooks` entry.
  defp resolve_object_ref(facts, {:options, {:ident, name}}, seen) do
    case facts.bindings do
      %{^name => {:object, id}} ->
        resolve_object_ref(facts, Extractor.hooks_entry(facts.objects[id].entries), seen)

      _other ->
        %__MODULE__{open: [:dynamic]}
    end
  end

  defp resolve_object_ref(_facts, {:options, _ref}, _seen), do: %__MODULE__{open: [:dynamic]}

  defp resolve_object_ref(facts, {:object, id}, seen) do
    %Object{entries: entries} = Map.fetch!(facts.objects, id)
    Enum.reduce(entries, %__MODULE__{}, &merge(&2, entry_names(facts, &1, seen)))
  end

  defp resolve_object_ref(facts, {:ident, name}, seen) do
    cond do
      MapSet.member?(seen, name) ->
        %__MODULE__{}

      Map.has_key?(facts.bindings, name) ->
        seen = MapSet.put(seen, name)

        facts
        |> resolve_object_ref(facts.bindings[name], seen)
        |> merge(assigned_names(facts, name, seen))

      Map.has_key?(facts.imports, name) ->
        {source, imported} = facts.imports[name]

        merge(
          %__MODULE__{open: [{:import, source, imported}]},
          assigned_names(facts, name, MapSet.put(seen, name))
        )

      true ->
        %__MODULE__{open: [:dynamic]}
    end
  end

  defp resolve_object_ref(_facts, :other, _seen), do: %__MODULE__{open: [:dynamic]}

  defp entry_names(_facts, {:key, name, ref}, _seen), do: %__MODULE__{names: %{name => ref}}
  defp entry_names(facts, {:spread, ref}, seen), do: resolve_object_ref(facts, ref, seen)
  defp entry_names(_facts, {:method, _name}, _seen), do: %__MODULE__{}
  defp entry_names(_facts, :computed, _seen), do: %__MODULE__{open: [:dynamic]}

  defp assigned_names(facts, name, seen) do
    member =
      for {^name, key, ref} <- facts.member_assigns, reduce: %__MODULE__{} do
        acc -> merge(acc, %__MODULE__{names: %{key => ref}})
      end

    for {^name, refs} <- facts.object_assigns, ref <- refs, reduce: member do
      acc -> merge(acc, resolve_object_ref(facts, ref, seen))
    end
  end

  @doc """
  Resolves the names `import * as X` binds from this file: every named
  export. Export forms the extractor cannot enumerate (`export * from`,
  destructuring) leave the set open.
  """
  @spec namespace(Facts.t()) :: t()
  def namespace(%Facts{} = facts) do
    names = for {name, ref} <- facts.exports, is_binary(name), into: %{}, do: {name, ref}
    %__MODULE__{names: names, open: if(facts.exports_open, do: [:dynamic], else: [])}
  end

  defp merge(%__MODULE__{} = a, %__MODULE__{} = b),
    do: %__MODULE__{names: Map.merge(a.names, b.names), open: Enum.uniq(a.open ++ b.open)}
end
