defmodule Soundcheck.Analysis.Handlers do
  @moduledoc false
  # Reads LiveView callback handlers and message emitters from compiled
  # modules' expanded ASTs.
  #
  # A handler set is `closed?` when soundcheck can list every message the
  # module accepts: the module carries debug info, and no `attach_hook/4` in
  # the module or in its `on_mount` hooks, declared in the module or by the
  # `live_session` of a route to it, targets the callback's stage. The scan
  # follows calls into the project's own functions, so a helper that attaches
  # the hook counts. Rules report an unhandled message only against a closed
  # set.
  #
  # Each public function memoizes its AST walks per module per run through
  # `Soundcheck.Once`: rules ask once per emitter, and every fresh answer
  # walks the module's whole expanded AST.
  #
  # Expansion shapes these functions read (verified on LiveView 1.2 and
  # Elixir 1.18 through 1.20):
  #
  #   * `"prefix" <> rest` in a head is `<<"prefix", rest::binary>>`;
  #   * `when event in ["a", "b"]` is an `:erlang.orelse` chain of
  #     `:erlang."=:="(event, "a")`;
  #   * `start_async/3` is `Phoenix.LiveView.Async.start_async/4`;
  #   * `send/2` and `Process.send/3` are `:erlang.send/2,3`, and `self()` is
  #     `:erlang.self()`;
  #   * `Process.send_after/3` stays as written on Elixir 1.20 and is
  #     `:erlang.send_after(time, pid, message)` on Elixir 1.19 and earlier.

  alias Soundcheck.Analysis.MountHooks
  alias Soundcheck.Beam.DebugInfo
  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Once

  @type pattern ::
          {:literal, String.t()}
          | {:prefix, String.t()}
          | {:atom, atom()}
          | {:tagged, atom(), pos_integer()}
          | {:tuple, pos_integer()}
          | :any
          | :other

  @type message :: {:atom, atom()} | {:tagged, atom(), pos_integer()}

  defmodule HandlerSet do
    @moduledoc false
    # The messages one callback stage of a module accepts. `open_reasons`
    # lists why the set may be incomplete (`:attach_hook`,
    # `:hook_module_unreadable`); the set is `closed?` when it lists none.
    @enforce_keys [:patterns, :closed?, :open_reasons]
    defstruct [:patterns, :closed?, :open_reasons]

    @type t :: %__MODULE__{
            patterns: [Soundcheck.Analysis.Handlers.pattern()],
            closed?: boolean(),
            open_reasons: [Soundcheck.Diagnostic.reason()]
          }

    @spec new([Soundcheck.Analysis.Handlers.pattern()], [Soundcheck.Diagnostic.reason()]) :: t()
    def new(patterns, open_reasons),
      do: %__MODULE__{patterns: patterns, closed?: open_reasons == [], open_reasons: open_reasons}

    @doc """
    The resolution of a finding that `set` leaves unhandled: resolved when
    the set is closed, unverifiable for its first open reason otherwise.
    """
    @spec resolution(t()) :: Soundcheck.Diagnostic.resolution()
    def resolution(%__MODULE__{open_reasons: []}), do: :resolved
    def resolution(%__MODULE__{open_reasons: [reason | _]}), do: {:unverifiable, reason}
  end

  defmodule Sender do
    @moduledoc false
    # A call that delivers a message to a callback: `start_async` to
    # `handle_async/3`, `send` to `handle_info/2`. Macro-expanded calls
    # (`start_async`) carry no column; `Soundcheck.Analysis.LiveModules.span/2`
    # recovers it from source.
    @enforce_keys [:message, :line, :call]
    defstruct [:message, :line, :column, :call]

    @type t :: %__MODULE__{
            message: Soundcheck.Analysis.Handlers.message(),
            line: pos_integer(),
            column: pos_integer() | nil,
            call: String.t()
          }
  end

  defmodule Summary do
    @moduledoc false
    # What one function does itself: the stages it attaches hooks to (`:any`
    # for a stage that is not a literal atom) and the functions it calls or
    # captures. Cached per module. A callee's count is the argument count of
    # the call node, which for AST forms such as `__block__` can exceed the
    # 255 an arity allows.
    defstruct stages: MapSet.new(), callees: []

    @type t :: %__MODULE__{
            stages: MapSet.t(atom()),
            callees: [{module(), {atom(), non_neg_integer()}}]
          }
  end

  defmodule Reach do
    @moduledoc false
    # What a function attaches through every function it reaches: the
    # union of their stages, and `unreadable?` when the walk reached a
    # project module without debug info. Cached per function.
    defstruct stages: MapSet.new(), unreadable?: false

    @type t :: %__MODULE__{stages: MapSet.t(atom()), unreadable?: boolean()}
  end

  @type handler_set :: HandlerSet.t()

  @stages %{handle_event: 3, handle_info: 2, handle_async: 3}

  @doc """
  Returns the handler set for `stage` (`:handle_event`, `:handle_info`, or
  `:handle_async`) of `module`, or `{:error, reason}` when the module cannot
  be read. `route_hooks` are the `live_session` hooks of the project's
  live routes (`MountHooks.route_hooks/1`), which may attach handlers.

  The clause patterns and each module's `attach_hook` scan are memoized per
  module and stage; which hook modules apply depends on `route_hooks`, so
  each call works that out afresh.
  """
  @spec handler_set(module(), atom(), MountHooks.route_hooks()) ::
          {:ok, handler_set()} | {:error, DebugInfo.error()}
  def handler_set(module, stage, route_hooks) when is_map_key(@stages, stage) do
    with {:ok, patterns} <- patterns(module, stage) do
      {:ok, HandlerSet.new(patterns, attach_hook_reasons(module, stage, route_hooks))}
    end
  end

  defp patterns(module, stage) do
    Once.run({__MODULE__, :patterns, module, stage}, fn ->
      with {:ok, clauses} <- DebugInfo.clauses(module, stage, Map.fetch!(@stages, stage)),
           do: {:ok, Enum.flat_map(clauses, &clause_patterns(&1, stage))}
    end)
  end

  @typedoc """
  The head of a `handle_event/3` clause: the literal event with the string
  keys its params pattern requires, or `:any` for a clause whose event is
  not a literal.
  """
  @type event_head :: {event :: String.t(), keys :: [String.t()]} | :any

  @doc """
  Returns the head of each `handle_event/3` clause of `module`, in clause
  order. Memoized per module: reading the clauses copies the module's
  whole definition out of the cache, and the heads hold no clause body.
  """
  @spec event_heads(module()) :: {:ok, [event_head()]} | {:error, DebugInfo.error()}
  def event_heads(module) do
    Once.run({__MODULE__, :event_heads, module}, fn ->
      with {:ok, clauses} <- DebugInfo.clauses(module, :handle_event, 3),
           do: {:ok, Enum.map(clauses, &event_head/1)}
    end)
  end

  defp event_head({_meta, [event, params, _socket], _guards, _body}) when is_binary(event) do
    {event, for({key, _value} <- map_pattern_pairs(params), is_binary(key), do: key)}
  end

  defp event_head({_meta, _args, _guards, _body}), do: :any

  @doc """
  The `{key, value}` pairs a map pattern requires, including both sides of
  a `=` binding. Any other pattern requires none.
  """
  @spec map_pattern_pairs(Macro.t()) :: [{Macro.t(), Macro.t()}]
  def map_pattern_pairs({:%{}, _, pairs}), do: pairs

  def map_pattern_pairs({:=, _, [left, right]}),
    do: Enum.flat_map([left, right], &map_pattern_pairs/1)

  def map_pattern_pairs(_pattern), do: []

  @doc "Returns `true` when a pattern in `set` accepts `message`."
  @spec handles?(handler_set(), message() | {:literal, String.t()}) :: boolean()
  def handles?(%HandlerSet{patterns: patterns}, message),
    do: Enum.any?(patterns, &matches?(&1, message))

  @doc """
  Returns the `start_async/3` calls in `module` whose name is a literal atom
  or a tuple tagged with one.
  """
  @spec async_starts(module()) :: {:ok, [Sender.t()]} | {:error, DebugInfo.error()}
  def async_starts(module),
    do: Once.run({__MODULE__, :async_starts, module}, fn -> read_async_starts(module) end)

  defp read_async_starts(module) do
    collect_calls(module, fn
      {{:., _, [async, :start_async]}, meta, [_socket, name | _]}
      when async in [Phoenix.LiveView.Async, Phoenix.LiveView] ->
        emitter(message(name), meta, "start_async")

      _node ->
        nil
    end)
  end

  @doc """
  Returns the messages `module` sends to its own process with `send/2`,
  `Process.send/3`, or `Process.send_after/3,4`, when the message is a
  literal atom or a tuple tagged with one.
  """
  @spec self_sends(module()) :: {:ok, [Sender.t()]} | {:error, DebugInfo.error()}
  def self_sends(module),
    do: Once.run({__MODULE__, :self_sends, module}, fn -> read_self_sends(module) end)

  defp read_self_sends(module) do
    collect_calls(module, fn
      {{:., _, [:erlang, :send]}, meta, [self, message | _]} ->
        if self?(self), do: emitter(message(message), meta, "send")

      {{:., _, [Process, :send_after]}, meta, [self, message | _]} ->
        if self?(self), do: emitter(message(message), meta, "Process.send_after")

      # Elixir 1.19 and earlier inline `Process.send_after/3,4`.
      {{:., _, [:erlang, :send_after]}, meta, [_time, self, message | _]} ->
        if self?(self), do: emitter(message(message), meta, "Process.send_after")

      _node ->
        nil
    end)
  end

  # ── Handler patterns ──

  defp clause_patterns({_meta, [first | _], guards, _body}, :handle_event),
    do: event_patterns(first, guards)

  defp clause_patterns({_meta, [first | _], _guards, _body}, _stage), do: [term_pattern(first)]

  defp event_patterns(binary, _guards) when is_binary(binary), do: [{:literal, binary}]

  defp event_patterns({:<<>>, _, [{:"::", _, [prefix, _type]} | _rest]}, _guards)
       when is_binary(prefix), do: [{:prefix, prefix}]

  defp event_patterns({:=, _, [left, right]}, guards) do
    case {event_patterns(left, guards), event_patterns(right, guards)} do
      {[:any], specific} -> specific
      {specific, _right} -> specific
    end
  end

  defp event_patterns({name, _, context} = var, guards) when is_atom(name) and is_atom(context) do
    case guard_literals(guards, var) do
      {:ok, literals} -> Enum.map(literals, &{:literal, &1})
      :error -> [:any]
    end
  end

  defp event_patterns(_pattern, _guards), do: [:any]

  # A guard that is a chain of `var =:= "literal"` alternatives restricts the
  # event to those literals; any other guard leaves the clause open.
  defp guard_literals([guard], var), do: or_literals(guard, var)
  defp guard_literals(_guards, _var), do: :error

  defp or_literals({{:., _, [:erlang, :orelse]}, _, [left, right]}, var) do
    with {:ok, left} <- or_literals(left, var),
         {:ok, right} <- or_literals(right, var),
         do: {:ok, left ++ right}
  end

  defp or_literals({{:., _, [:erlang, :"=:="]}, _, [{name, _, _}, literal]}, {name, _, _})
       when is_binary(literal), do: {:ok, [literal]}

  defp or_literals(_guard, _var), do: :error

  defp term_pattern(atom) when is_atom(atom), do: {:atom, atom}
  defp term_pattern({tag, _second}) when is_atom(tag), do: {:tagged, tag, 2}
  defp term_pattern({_first, _second}), do: {:tuple, 2}

  defp term_pattern({:{}, _, [tag | _] = elements}) when is_atom(tag),
    do: {:tagged, tag, length(elements)}

  defp term_pattern({:{}, _, elements}) when is_list(elements), do: {:tuple, length(elements)}

  defp term_pattern({:=, _, [left, right]}) do
    case {term_pattern(left), term_pattern(right)} do
      {:any, specific} -> specific
      {specific, _right} -> specific
    end
  end

  defp term_pattern({name, _, context}) when is_atom(name) and is_atom(context), do: :any
  defp term_pattern(_pattern), do: :other

  defp matches?(:any, _message), do: true
  defp matches?(pattern, pattern), do: true
  defp matches?({:prefix, prefix}, {:literal, event}), do: String.starts_with?(event, prefix)
  defp matches?({:tuple, size}, {:tagged, _tag, size}), do: true
  defp matches?(_pattern, _message), do: false

  # ── attach_hook ──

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
  """
  @spec attach_hook_reasons(module(), atom(), MountHooks.route_hooks()) ::
          [Soundcheck.Diagnostic.reason()]
  def attach_hook_reasons(module, stage, route_hooks) do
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

        # A helper without debug info could attach any stage, so it opens
        # every set the walk reaches it from.
        attached ++ if(unreadable?, do: [:hook_module_unreadable], else: [])

      {:error, _reason} ->
        [:hook_module_unreadable]
    end
  end

  # The stages `module` attaches hooks to, itself or through the project
  # functions it reaches; `:any` stands for a stage that is not a literal
  # atom. `unreadable?` is set when the walk reached a project module without
  # debug info, whose own calls are unknown. One walk answers every stage, so
  # it is memoized per module; `reach_from/1` memoizes per function.
  defp attached_stages(module) do
    Once.run({__MODULE__, :attached_stages, module}, fn ->
      with {:ok, functions} <- function_summaries(module) do
        {:ok, reach_from(for({name_arity, _summary} <- functions, do: {module, name_arity}))}
      end
    end)
  end

  # What the functions in `starts` reach. The walk is Tarjan's strongly
  # connected components algorithm: functions that call each other in a
  # cycle reach the same hooks, so each component gets one result, the union
  # of its members' own stages and of the results of the functions they
  # call. The walk stores every finished function's result in the cache, and
  # a walk from another module reads it instead of following the calls
  # again, so a run follows each project function once.
  #
  # The walk reads and stores results with `Once.fetch/1` and `Once.put/2`,
  # not `Once.run/2`: a walk that held a claim on one function while it
  # waited for another would deadlock with a walk that entered the same
  # cycle from the other side. Two walks that meet compute the same result
  # twice.
  #
  # `walk` holds:
  #
  #   * `sums` - the summaries read so far (`nil` for a module not followed,
  #     `:unreadable` for a project module without debug info), so a walk
  #     reads each module once;
  #   * `next`, `index`, `low`, `stack` - Tarjan's counter, visit order,
  #     lowest order reached, and the functions whose component is open;
  #   * `open` - what each function on the stack reaches so far;
  #   * `done` - the final result of each function in a closed component.
  defp reach_from(starts) do
    walk = %{sums: %{}, next: 0, index: %{}, low: %{}, stack: [], open: %{}, done: %{}}

    {result, _walk} =
      Enum.reduce(starts, {%Reach{}, walk}, fn function, {result, walk} ->
        # The stack is empty here, so the visit closes every component it
        # opens, the start's included.
        {:done, reached, walk} = visit(function, walk)
        {merge(result, reached), walk}
      end)

    result
  end

  # `{:done, result, walk}` for a function whose result is final, and
  # `{:open, walk}` for one on the stack, which calls back into a caller.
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

  # `function` is the first function the walk entered of its component: the
  # stack holds the other members above it.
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

  # `%{{name, arity} => Summary.t()}`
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

  # A capture (`&on_event/3`, `&Hooks.on_event/3`) names the function it
  # calls; the walk stops there so the inner `Hooks.on_event()` is not read
  # as a call with no arguments.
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

  # ── Senders ──

  defp collect_calls(module, fun) do
    with {:ok, %DebugInfo.Info{definitions: definitions}} <- DebugInfo.definitions(module) do
      emitters =
        for {_name_arity, _kind, _meta, clauses} <- definitions,
            {_meta, _args, _guards, body} <- clauses,
            emitter <- calls_in(body, fun),
            do: emitter

      {:ok, emitters |> Enum.uniq() |> Enum.sort_by(&{&1.line, &1.column})}
    end
  end

  defp calls_in(body, fun) do
    for node <- Macro.prewalker(body), emitter = fun.(node), do: emitter
  end

  # Only calls written in the module's own file carry no `:file` metadata;
  # code injected by another module's macro may point elsewhere.
  defp emitter(nil, _meta, _call), do: nil

  defp emitter(message, meta, call) do
    if meta[:line] && !meta[:file],
      do: %Sender{message: message, line: meta[:line], column: meta[:column], call: call}
  end

  defp message(atom) when is_atom(atom) and not is_nil(atom) and not is_boolean(atom),
    do: {:atom, atom}

  defp message({tag, _second}) when is_atom(tag) and not is_nil(tag), do: {:tagged, tag, 2}

  defp message({:{}, _, [tag | _] = elements}) when is_atom(tag),
    do: {:tagged, tag, length(elements)}

  defp message(_dynamic), do: nil

  defp self?({{:., _, [:erlang, :self]}, _, []}), do: true
  defp self?(_target), do: false
end
