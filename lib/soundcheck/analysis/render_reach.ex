defmodule Soundcheck.Analysis.RenderReach do
  @moduledoc false

  alias Soundcheck.Analysis.Components
  alias Soundcheck.Analysis.Guards
  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Diagnostic
  alias Soundcheck.Heex.Template
  alias Soundcheck.Span

  @doc """
  Traces a template location back to the LiveViews that render it.
  A view is guarded only if every path crosses a condition we cannot prove.
  """
  @spec views(Template.t(), Span.t(), Components.Index.t()) ::
          Diagnostic.resolved(%{module() => boolean()})
  def views(template, span, index), do: root_reach(template, span, index, MapSet.new(), false)

  @doc """
  The LiveViews that render LiveComponent `module`, along every render
  path, given the index from `Soundcheck.Analysis.Components.render_index/1`.
  """
  @spec parent_views(module(), Components.Index.t()) :: Diagnostic.resolved([module()])
  def parent_views(module, index) do
    with {:ok, reach} <- via_sites({:live_component, module}, nil, index, MapSet.new(), false),
         do: {:ok, reach |> Map.keys() |> Enum.sort()}
  end

  defp root_reach(%Template{owner: nil}, _span, _index, _seen, _guarded?),
    do: {:unverifiable, :no_render_path}

  defp root_reach(%Template{owner: owner} = template, span, index, seen, guarded?),
    do: owner_reach(owner, {template, span}, index, seen, guarded?)

  # A nil location means we entered the whole function through delegation or
  # a LiveComponent's parent.
  defp owner_reach({module, fun} = owner, location, index, seen, guarded?) do
    if MapSet.member?(seen, owner) do
      {:ok, %{}}
    else
      seen = MapSet.put(seen, owner)

      case {Introspect.live(module), fun} do
        {{:ok, %{kind: :view}}, :render} ->
          {:ok, %{module => guarded? or conditions(location) != []}}

        {{:ok, %{kind: :component}}, :render} ->
          via_sites({:live_component, module}, location, index, seen, guarded?)

        {{:error, :not_loadable}, _fun} ->
          {:unverifiable, :not_loadable}

        {_live_or_not, fun} ->
          via_sites({:function, module, fun}, location, index, seen, guarded?)
      end
    end
  end

  defp conditions({template, span}), do: Guards.conditions(template.root, span)
  defp conditions(nil), do: []

  # If all callers rule out the element and nobody delegates here, it never
  # renders. Delegation supplies no explicit attrs to prove a guard.
  defp via_sites(callee, location, index, seen, guarded?) do
    guards = if location, do: Guards.at(elem(location, 0).root, elem(location, 1)), else: []
    conditions = conditions(location)
    sites = Map.get(index.sites, callee, [])
    delegators = Map.get(index.delegators, callee, [])

    if sites == [] and delegators == [] do
      {:unverifiable, :no_render_path}
    else
      site_hops =
        for {_template, element} = site <- sites,
            not Guards.excluded?(guards, element, callee),
            do: {site, guarded? or not Guards.holds?(conditions, element, callee)}

      delegation_hops =
        for owner <- delegators, do: {{:owner, owner}, guarded? or conditions != []}

      union_reach(site_hops ++ delegation_hops, index, seen)
    end
  end

  # Every hop's path must resolve; the first unverifiable one decides. A
  # view reached on any unguarded path is unguarded.
  defp union_reach(hops, index, seen) do
    Enum.reduce_while(hops, {:ok, %{}}, fn {hop, guarded?}, {:ok, acc} ->
      case hop_reach(hop, index, seen, guarded?) do
        {:ok, reach} -> {:cont, {:ok, Map.merge(acc, reach, fn _view, a, b -> a and b end)}}
        unverifiable -> {:halt, unverifiable}
      end
    end)
  end

  defp hop_reach({:owner, owner}, index, seen, guarded?),
    do: owner_reach(owner, nil, index, seen, guarded?)

  defp hop_reach({template, element}, index, seen, guarded?),
    do: root_reach(template, element.span, index, seen, guarded?)
end
