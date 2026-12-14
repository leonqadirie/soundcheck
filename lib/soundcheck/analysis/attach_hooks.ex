defmodule Soundcheck.Analysis.AttachHooks do
  @moduledoc false
  # A lifecycle hook can intercept a callback before the module's own clause
  # runs. Check the module, its mount hooks and the route's session hooks
  # before reporting a missing callback.

  alias Soundcheck.Analysis.MountHooks
  alias Soundcheck.Beam.DebugInfo
  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Graph.RouteHooks
  alias Soundcheck.Once

  defmodule Summary do
    @moduledoc false
    # Direct hook stages and calls or captures, before following callees. A
    # dynamic stage counts as `:any`. AST nodes such as `__block__` can have
    # more than 255 arguments, so the count need not fit an arity.
    defstruct stages: MapSet.new(), callees: []

    @type t :: %__MODULE__{
            stages: MapSet.t(atom()),
            callees: [{module(), {atom(), non_neg_integer()}}]
          }
  end

  defmodule Reach do
    @moduledoc false
    # Combine direct and indirect stages. An unreadable project module could
    # attach a hook at any stage.
    defstruct stages: MapSet.new(), unreadable?: false

    @type t :: %__MODULE__{stages: MapSet.t(atom()), unreadable?: boolean()}
  end

  @doc """
  Why `stage` of `module` may run code soundcheck does not read:
  `attach_hook(socket, name, stage, fun)` adds a handler, and a hook that
  halts keeps LiveView from calling the module's own callback. The call may
  sit in the module, in any of its `on_mount` hook modules, or in a project
  function they call or capture, directly or through other project
  functions. Calls into dependencies and the standard library are not
  followed, nor are calls whose module or function is dynamic (`apply/3`).
  Returns `[]` when no hook attaches to `stage`, which can be any lifecycle
  stage.

  The scan of each module is memoized; which hook modules apply depends on
  `route_hooks`, so each call works that out afresh.
  """
  @spec reasons(module(), atom(), RouteHooks.t()) ::
          [Soundcheck.Diagnostic.reason()]
  def reasons(module, stage, route_hooks) do
    [module | MountHooks.hook_modules(module, route_hooks)]
    |> Enum.uniq()
    |> Enum.flat_map(&attach_reasons(&1, stage))
    |> Enum.uniq()
  end

  defp attach_reasons(module, stage) do
    case attached_stages(module) do
      {:ok, %Reach{stages: stages, unreadable?: unreadable?}} ->
        attached =
          if MapSet.member?(stages, stage) or MapSet.member?(stages, :any),
            do: [:attach_hook],
            else: []

        attached ++ if(unreadable?, do: [:hook_module_unreadable], else: [])

      {:error, _reason} ->
        [:hook_module_unreadable]
    end
  end

  # One walk covers all stages for the module. `reach_from/1` also caches
  # results per function so other modules can reuse them.
  defp attached_stages(module) do
    Once.run({__MODULE__, :attached_stages, module}, fn ->
      with {:ok, functions} <- function_summaries(module) do
        {:ok, reach_from(for({name_arity, _summary} <- functions, do: {module, name_arity}))}
      end
    end)
  end

  # Tarjan's algorithm groups mutually recursive functions. Each group
  # reaches the same hooks: combine the members' direct stages with the
  # results of callees outside the group.
  #
  # Cache only finished results. Holding a `Once.run/2` claim while
  # following calls could deadlock two walks that enter a cycle from
  # opposite sides. Concurrent walks can safely repeat work instead.
  #
  # `sums` caches module summaries (`nil` outside the project, `:unreadable`
  # for missing debug info). `index` records visit order and `low` the
  # earliest reachable stack index. `open` holds partial results for stack
  # members and `done` holds final results.
  defp reach_from(starts) do
    walk = %{sums: %{}, next: 0, index: %{}, low: %{}, stack: [], open: %{}, done: %{}}

    {result, _walk} =
      Enum.reduce(starts, {%Reach{}, walk}, fn function, {result, walk} ->
        # Each start enters with an empty stack, so the visit must close its
        # own component.
        {:done, reached, walk} = visit(function, walk)
        {merge(result, reached), walk}
      end)

    result
  end

  # An open function still depends on a caller on the stack.
  defp visit(function, walk) do
    case walk do
      %{done: %{^function => result}} -> {:done, result, walk}
      %{index: %{^function => _index}} -> {:open, walk}
      _unseen -> enter(function, walk)
    end
  end

  defp enter({module, name_arity} = function, walk) do
    {sums, functions} = summaries_of(walk.sums, module)
    walk = %{walk | sums: sums}

    case functions do
      :unreadable ->
        {:done, %Reach{unreadable?: true}, walk}

      %{^name_arity => summary} ->
        case Once.fetch(reached_key(function)) do
          {:ok, result} -> {:done, result, %{walk | done: Map.put(walk.done, function, result)}}
          :miss -> connect(function, summary, walk)
        end

      _not_followed ->
        {:done, %Reach{}, walk}
    end
  end

  defp connect(function, %Summary{} = summary, walk) do
    index = walk.next

    walk = %{
      walk
      | next: index + 1,
        index: Map.put(walk.index, function, index),
        low: Map.put(walk.low, function, index),
        stack: [function | walk.stack],
        open: Map.put(walk.open, function, %Reach{stages: summary.stages})
    }

    walk =
      summary.callees
      |> Enum.uniq()
      |> Enum.reduce(walk, fn callee, walk ->
        case visit(callee, walk) do
          {:done, result, walk} ->
            %{walk | open: Map.update!(walk.open, function, &merge(&1, result))}

          {:open, walk} ->
            %{walk | low: Map.update!(walk.low, function, &min(&1, Map.fetch!(walk.low, callee)))}
        end
      end)

    if Map.fetch!(walk.low, function) == index, do: close(function, walk), else: {:open, walk}
  end

  # The component's first visitor sits below all its other members on the
  # stack.
  defp close(function, walk) do
    {above, [^function | stack]} = Enum.split_while(walk.stack, &(&1 != function))
    members = [function | above]
    result = Enum.reduce(members, %Reach{}, &merge(&2, Map.fetch!(walk.open, &1)))
    for member <- members, do: Once.put(reached_key(member), result)

    walk = %{
      walk
      | stack: stack,
        open: Map.drop(walk.open, members),
        done: Enum.reduce(members, walk.done, &Map.put(&2, &1, result))
    }

    {:done, result, walk}
  end

  defp reached_key(function), do: {__MODULE__, :reached, function}

  defp merge(%Reach{} = left, %Reach{} = right) do
    %Reach{
      stages: MapSet.union(left.stages, right.stages),
      unreadable?: left.unreadable? or right.unreadable?
    }
  end

  defp summaries_of(sums, module) do
    case sums do
      %{^module => functions} ->
        {sums, functions}

      _unread ->
        functions = if Introspect.project_module?(module), do: read_summaries(module)
        {Map.put(sums, module, functions), functions}
    end
  end

  defp read_summaries(module) do
    case function_summaries(module) do
      {:ok, functions} -> functions
      {:error, _reason} -> :unreadable
    end
  end

  defp function_summaries(module) do
    Once.run({__MODULE__, :function_summaries, module}, fn ->
      with {:ok, %DebugInfo.Info{definitions: definitions}} <- DebugInfo.definitions(module) do
        {:ok,
         Map.new(definitions, fn {name_arity, _kind, _meta, clauses} ->
           {name_arity, summarize(clauses, module)}
         end)}
      end
    end)
  end

  defp summarize(clauses, module) do
    Enum.reduce(clauses, %Summary{}, fn {_meta, _args, _guards, body}, summary ->
      {_body, summary} = Macro.prewalk(body, summary, &collect(&1, &2, module))
      summary
    end)
  end

  defp collect(
         {{:., _, [Phoenix.LiveView, :attach_hook]}, _, [_socket, _name, stage, _fun]} = node,
         summary,
         _module
       ) do
    stage = if is_atom(stage), do: stage, else: :any
    {node, %{summary | stages: MapSet.put(summary.stages, stage)}}
  end

  # Stop at `&Hooks.on_event/3` so the inner AST does not also count as a
  # zero-argument call.
  defp collect({:&, _, [{:/, _, [{name, _, context}, arity]}]}, summary, module)
       when is_atom(name) and is_atom(context) and is_integer(arity),
       do: {nil, call(summary, module, name, arity)}

  defp collect({:&, _, [{:/, _, [{{:., _, [target, name]}, _, []}, arity]}]}, summary, _module)
       when is_atom(target) and is_atom(name) and is_integer(arity),
       do: {nil, call(summary, target, name, arity)}

  defp collect({{:., _, [target, name]}, _, args} = node, summary, _module)
       when is_atom(target) and is_atom(name) and is_list(args),
       do: {node, call(summary, target, name, length(args))}

  defp collect({name, _, args} = node, summary, module) when is_atom(name) and is_list(args),
    do: {node, call(summary, module, name, length(args))}

  defp collect(node, summary, _module), do: {node, summary}

  defp call(summary, module, name, arity),
    do: %{summary | callees: [{module, {name, arity}} | summary.callees]}
end
