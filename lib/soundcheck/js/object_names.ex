defmodule Soundcheck.JS.ObjectNames do
  @moduledoc false

  alias Soundcheck.JS.Extractor
  alias Soundcheck.JS.Extractor.Facts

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
  def registry(%Facts{} = facts),
    do: merge_all(facts.live_sockets, &resolve(facts, &1.hooks, MapSet.new()))

  @doc """
  Resolves the keys of the object `ref` points to within this file, following
  bindings, member assignments, `Object.assign`, and spreads. Returns the
  same shape as `registry/1`.
  """
  @spec resolve(Facts.t(), Extractor.ref()) :: t()
  def resolve(%Facts{} = facts, ref), do: resolve(facts, ref, MapSet.new())

  defp resolve(_facts, nil, _seen), do: %__MODULE__{}

  # LiveSocket options passed as a variable: follow the binding to its object
  # literal and take its `hooks` entry.
  defp resolve(facts, {:options, {:ident, name}}, seen) do
    case facts.bindings do
      %{^name => {:object, id}} ->
        resolve(facts, Extractor.hooks_entry(facts.objects[id].entries), seen)

      _other ->
        open(:dynamic)
    end
  end

  defp resolve(facts, {:object, id}, seen),
    do: merge_all(Map.fetch!(facts.objects, id).entries, &entry_names(facts, &1, seen))

  defp resolve(facts, {:ident, name}, seen) do
    followed = MapSet.put(seen, name)

    cond do
      MapSet.member?(seen, name) ->
        %__MODULE__{}

      Map.has_key?(facts.bindings, name) ->
        merge(
          resolve(facts, facts.bindings[name], followed),
          assigned_names(facts, name, followed)
        )

      Map.has_key?(facts.imports, name) ->
        {source, imported} = facts.imports[name]
        merge(open({:import, source, imported}), assigned_names(facts, name, followed))

      true ->
        open(:dynamic)
    end
  end

  defp resolve(_facts, _other, _seen), do: open(:dynamic)

  defp entry_names(_facts, {:key, name, ref}, _seen), do: %__MODULE__{names: %{name => ref}}
  defp entry_names(facts, {:spread, ref}, seen), do: resolve(facts, ref, seen)
  defp entry_names(_facts, {:method, _name}, _seen), do: %__MODULE__{}
  defp entry_names(_facts, :computed, _seen), do: open(:dynamic)

  defp assigned_names(facts, name, seen) do
    member = for {^name, key, ref} <- facts.member_assigns, into: %{}, do: {key, ref}
    refs = for {^name, refs} <- facts.object_assigns, ref <- refs, do: ref
    merge(%__MODULE__{names: member}, merge_all(refs, &resolve(facts, &1, seen)))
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

  defp open(reason), do: %__MODULE__{open: [reason]}

  defp merge_all(items, fun), do: Enum.reduce(items, %__MODULE__{}, &merge(&2, fun.(&1)))

  defp merge(%__MODULE__{} = a, %__MODULE__{} = b),
    do: %__MODULE__{names: Map.merge(a.names, b.names), open: Enum.uniq(a.open ++ b.open)}
end
