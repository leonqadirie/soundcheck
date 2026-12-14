defmodule Soundcheck.Analysis.Events.Targets do
  @moduledoc false

  alias Soundcheck.Analysis.Components
  alias Soundcheck.Analysis.Events.Emitter
  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Diagnostic
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Template

  @target_depth 4

  @doc "Resolves an explicit event target through function component attributes."
  @spec resolve(Template.t(), Emitter.explicit_target(), Components.Index.t()) ::
          Diagnostic.resolved([module()])
  def resolve(template, :myself, index),
    do: target_component(template, :myself, index, @target_depth)

  def resolve(template, {:assign, key}, index),
    do: target_component(template, key, index, @target_depth)

  def resolve(template, :self_el, _index), do: own_root(template)
  def resolve(_template, {:selector, _selector}, _index), do: {:unverifiable, :css_selector}
  def resolve(_template, :dynamic, _index), do: {:unverifiable, :dynamic_target}

  # Only `@myself` identifies a component in a socket render. In a function
  # component, trace the attr back to the caller.
  defp target_component(%Template{owner: {_module, _fun} = owner}, key, index, depth),
    do: target_owner(owner, key, index, depth, MapSet.new())

  defp target_component(_template, _key, _index, _depth), do: {:unverifiable, :dynamic_target}

  defp target_owner({module, fun}, key, index, depth, seen) do
    case {Introspect.live(module), fun, key} do
      {{:ok, %{kind: :component}}, :render, :myself} ->
        {:ok, [module]}

      {{:ok, %{kind: :view}}, :render, :myself} ->
        {:unverifiable, :myself_outside_component}

      {{:ok, _live}, :render, _key} ->
        {:unverifiable, :dynamic_target}

      {{:error, :not_loadable}, _fun, :myself} ->
        {:unverifiable, :not_loadable}

      {{:error, :not_loadable}, _fun, _key} ->
        {:unverifiable, :dynamic_target}

      {_function_component, fun, key} ->
        forwarded_target({:function, module, fun}, key, index, depth, seen)
    end
  end

  # Every call site must pass the attr on as `{@myself}` or another `{@key}`
  # that resolves. A function already on the path (a recursive component)
  # adds no receivers.
  defp forwarded_target(_callee, _key, _index, 0, _seen), do: {:unverifiable, :dynamic_target}

  defp forwarded_target(callee, key, index, depth, seen) do
    sites = Map.get(index.sites, callee, [])
    delegators = Map.get(index.delegators, callee, [])
    seen? = MapSet.member?(seen, {callee, key})
    seen = MapSet.put(seen, {callee, key})

    cond do
      seen? ->
        {:ok, []}

      sites == [] and delegators == [] ->
        {:unverifiable, :no_render_path}

      true ->
        name = Atom.to_string(key)

        site_targets =
          for {caller, element} <- sites do
            attr = Enum.find(element.attrs, &(&1.name == name))
            site_target(caller, attr, index, depth - 1, seen)
          end

        delegated = for owner <- delegators, do: target_owner(owner, key, index, depth - 1, seen)
        union_modules(site_targets ++ delegated)
    end
  end

  defp site_target(
         %Template{owner: {_module, _fun} = owner},
         %Node.Attr{value: {:expr, ast, _source, _span}},
         index,
         depth,
         seen
       ) do
    case Emitter.expr_target(ast) do
      :myself -> target_owner(owner, :myself, index, depth, seen)
      {:assign, key} -> target_owner(owner, key, index, depth, seen)
      _other -> {:unverifiable, :dynamic_target}
    end
  end

  defp site_target(_caller, _attr, _index, _depth, _seen), do: {:unverifiable, :dynamic_target}

  defp union_modules(results) do
    Enum.reduce_while(results, {:ok, []}, fn
      {:ok, modules}, {:ok, acc} -> {:cont, {:ok, modules ++ acc}}
      unverifiable, _acc -> {:halt, unverifiable}
    end)
    |> case do
      {:ok, modules} -> {:ok, modules |> Enum.uniq() |> Enum.sort()}
      unverifiable -> unverifiable
    end
  end

  # `pushEventTo(this.el, ...)` from a hook goes to the LiveComponent or
  # LiveView whose own render contains the hook's element.
  defp own_root(%Template{owner: {module, :render}}) do
    case Introspect.live(module) do
      {:ok, _live} -> {:ok, [module]}
      {:error, _reason} -> {:unverifiable, :not_loadable}
    end
  end

  defp own_root(_template), do: {:unverifiable, :self_el_in_function_component}
end
