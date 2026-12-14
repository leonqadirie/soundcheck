defmodule Soundcheck.Analysis.Events do
  @moduledoc false
  # An untargeted event goes to the LiveView on each render path, even
  # inside a LiveComponent. `@myself` targets the LiveComponent in its own
  # render. In a function component, the caller supplies `@myself` like any
  # other attr, so follow forwarded targets and event names back to each
  # call site.

  alias Soundcheck.Analysis.Components
  alias Soundcheck.Analysis.Events.Emitter
  alias Soundcheck.Analysis.Handlers
  alias Soundcheck.Analysis.MountHooks
  alias Soundcheck.Analysis.RenderReach
  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Template

  @target_depth 4

  @type receivers :: Diagnostic.resolved([module()])

  @type site ::
          {:ok, Template.t(), Emitter.t()}
          | {:unverifiable, Template.t(), Emitter.t(), Diagnostic.reason()}

  @doc """
  Streams expanded template emitters in source order. When forwarding
  fails, keeps the original template and emitter for diagnostics.
  Needs `:render_index` and `:js_helpers`.
  """
  @spec sites(Graph.t()) :: Enumerable.t(site())
  def sites(%Graph{} = graph) do
    index = Graph.render_index(graph)
    helpers = Graph.js_helpers(graph)

    Stream.flat_map(graph.templates, fn template ->
      Stream.flat_map(
        Emitter.from_template(template, helpers),
        &expanded_sites(template, &1, index)
      )
    end)
  end

  defp expanded_sites(template, emitter, index) do
    Enum.map(expand(template, emitter, index), fn
      {:ok, _template, _emitter} = site -> site
      {:unverifiable, reason} -> {:unverifiable, template, emitter, reason}
    end)
  end

  @doc """
  Resolves the modules that receive `emitter` from `template`, given the
  index from `Soundcheck.Analysis.Components.render_index/1`. A call
  site whose attrs rule out an `:if` guard around the emitter
  (`Soundcheck.Analysis.Guards`) renders no route to it.
  """
  @spec receivers(Template.t(), Emitter.t(), Components.Index.t()) :: receivers()
  def receivers(%Template{} = template, emitter, index) do
    with {:ok, reach} <- receiver_reach(template, emitter, index),
         do: {:ok, reach |> Map.keys() |> Enum.sort()}
  end

  @doc """
  Like `receivers/3`, but maps each receiving module to whether every
  render path from `emitter` to it crosses a condition (`:if`, or an EEx
  `if`, `unless`, `case`, or `cond`) that no call site on the path proves.
  The emitter may never render for a guarded receiver.
  """
  @spec receiver_reach(Template.t(), Emitter.t(), Components.Index.t()) ::
          Diagnostic.resolved(%{module() => boolean()})
  def receiver_reach(
        %Template{} = template,
        %{event: {:literal, _event}, target: target} = emitter,
        index
      ) do
    case target do
      :none -> RenderReach.views(template, emitter.span, index)
      :myself -> unguarded(target_component(template, :myself, index, @target_depth))
      {:assign, key} -> unguarded(target_component(template, key, index, @target_depth))
      :self_el -> unguarded(own_root(template))
      {:selector, _selector} -> {:unverifiable, :css_selector}
      :dynamic -> {:unverifiable, :dynamic_target}
    end
  end

  def receiver_reach(_template, %{event: _not_literal}, _index),
    do: {:unverifiable, :dynamic_event}

  defp unguarded({:ok, modules}), do: {:ok, Map.new(modules, &{&1, false})}
  defp unguarded(unverifiable), do: unverifiable

  @doc """
  Rewrites an emitter whose event a function component takes from an attr
  (`phx-click={@event}`) into one emitter per call site: a literal at the
  call site (`<.icon_button event="save">`) becomes an emitter there, routed
  from the calling template; a nested `@attr` forwards again, up to three
  levels; a `JS.push` at the call site contributes its literal events.

  Returns one entry per resolved call site, `{:ok, template, emitter}`, or
  `{:unverifiable, reason}` for paths that do not resolve. Emitters with a
  literal or dynamic event come back unchanged.
  """
  @spec expand(Template.t(), Emitter.t(), Components.Index.t()) ::
          [{:ok, Template.t(), Emitter.t()} | Diagnostic.unverifiable()]
  def expand(template, emitter, call_sites), do: expand(template, emitter, call_sites, 3)

  defp expand(template, %Emitter{event: {:forward, key}} = emitter, call_sites, depth) do
    case {forward_callee(template), emitter.target, depth} do
      {_callee, _target, 0} -> [{:unverifiable, :dynamic_event}]
      {nil, _target, _depth} -> [{:unverifiable, :dynamic_event}]
      {_callee, target, _depth} when target != :none -> [{:unverifiable, :dynamic_target}]
      {callee, :none, depth} -> forward_sites(callee, key, emitter.via, call_sites, depth)
    end
  end

  defp expand(template, emitter, _call_sites, _depth), do: [{:ok, template, emitter}]

  # The function component that owns the template, or `nil` when the owner
  # is a LiveView or LiveComponent render, where `@key` is a socket assign.
  defp forward_callee(%Template{owner: {module, :render}}) do
    case Introspect.live(module) do
      {:ok, _live} -> nil
      {:error, _reason} -> {:function, module, :render}
    end
  end

  defp forward_callee(%Template{owner: {module, fun}}), do: {:function, module, fun}

  defp forward_callee(_template), do: nil

  # A delegation hands over the caller's assigns, where the attr is a
  # socket assign soundcheck cannot read.
  defp forward_sites(callee, key, via, call_sites, depth) do
    case Map.get(call_sites.sites, callee, []) do
      [] ->
        if Map.has_key?(call_sites.delegators, callee),
          do: [{:unverifiable, :dynamic_event}],
          else: [{:unverifiable, :no_render_path}]

      sites ->
        name = Atom.to_string(key)

        for {caller, element} <- sites,
            %Node.Attr{name: attr, value: value} <- element.attrs,
            attr == name,
            result <- forwarded_value(caller, value, via, call_sites, depth) do
          result
        end
    end
  end

  defp forwarded_value(caller, {:string, event, _delimiter, span}, via, _call_sites, _depth),
    do: [{:ok, caller, %Emitter{event: {:literal, event}, target: :none, via: via, span: span}}]

  defp forwarded_value(caller, {:expr, ast, _source, span}, via, call_sites, depth) do
    case {Emitter.expr_event(ast), Emitter.js_pushes(ast, span.file)} do
      {{:forward, key}, _pushes} ->
        expand(
          caller,
          %Emitter{event: {:forward, key}, target: :none, via: via, span: span},
          call_sites,
          depth - 1
        )

      {_dynamic, []} ->
        [{:unverifiable, :dynamic_event}]

      {_dynamic, pushes} ->
        for push <- pushes, do: {:ok, caller, %{push | target: push.target || :none}}
    end
  end

  defp forwarded_value(_caller, nil, _via, _call_sites, _depth), do: []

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

  @doc """
  Checks `event` against each receiver's `handle_event/3` clauses. Returns
  `:handled`, `{:missing, [{module, handler_set}]}` when every receiver
  that lacks the event has a closed handler set, or `{:unverifiable,
  reason}` otherwise. `route_hooks` go to `Handlers.handler_set/3`.
  """
  @spec check_handled([module()], String.t(), MountHooks.route_hooks()) ::
          :handled | {:missing, [{module(), Handlers.handler_set()}]} | Diagnostic.unverifiable()
  def check_handled(receivers, event, route_hooks) do
    results =
      for module <- receivers,
          do: {module, Handlers.handler_set(module, :handle_event, route_hooks)}

    missing =
      for {module, {:ok, set}} <- results,
          not Handlers.handles?(set, {:literal, event}),
          do: {module, set}

    cond do
      Enum.any?(results, &match?({_module, {:error, _reason}}, &1)) ->
        {:unverifiable, :unreadable_receiver}

      missing == [] ->
        :handled

      Enum.any?(missing, fn {_module, set} -> not set.closed? end) ->
        {:unverifiable, :open_handlers}

      true ->
        {:missing, missing}
    end
  end
end
