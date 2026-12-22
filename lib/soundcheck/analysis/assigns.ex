defmodule Soundcheck.Analysis.Assigns do
  @moduledoc false
  # Interpret `mount/3` separately for HTTP and WebSocket renders. Follow
  # the branch when `connected?/1` decides the condition and join
  # alternatives otherwise. A redirect ends the path before render. An
  # unknown call that receives the socket could set any key, so it rules out
  # claims about missing assigns.
  #
  # Rewriting pipes into calls first makes the socket the first argument of
  # every assigning call.

  alias Soundcheck.Analysis.Calls
  alias Soundcheck.Analysis.Connected
  alias Soundcheck.Analysis.Traverse
  alias Soundcheck.Beam.DebugInfo
  alias Soundcheck.Elixir.ModuleIndex.Clause
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Template

  defmodule Result do
    @moduledoc false
    # `may` includes keys from any rendering path. `must` requires every
    # rendering path. `sockets` tracks aliases of the socket.
    defstruct may: MapSet.new(),
              must: MapSet.new(),
              open?: false,
              halted?: false,
              sockets: MapSet.new()

    @type t :: %__MODULE__{
            may: MapSet.t(atom()),
            must: MapSet.t(atom()),
            open?: boolean(),
            halted?: boolean(),
            sockets: MapSet.t(atom())
          }

    @doc """
    Joins two alternative paths: a key may be set if either path sets it,
    and must be set only if both do. The join is open if either path is,
    and halted only if both are.
    """
    @spec join(t(), t()) :: t()
    def join(%__MODULE__{} = a, %__MODULE__{} = b),
      do: %__MODULE__{
        may: MapSet.union(a.may, b.may),
        must: MapSet.intersection(a.must, b.must),
        open?: a.open? or b.open?,
        halted?: a.halted? and b.halted?,
        sockets: MapSet.union(a.sockets, b.sockets)
      }
  end

  @type result :: Result.t()

  @assigning [:assign, :assign_new, :update, :assign_async]

  @fixed %{stream: :streams, allow_upload: :uploads}

  # Socket functions after which the callback renders nothing.
  @halting [:push_navigate, :redirect]

  # Socket functions that change no assigns soundcheck tracks.
  @neutral [
    :connected?,
    :put_flash,
    :clear_flash,
    :push_event,
    :push_patch,
    :start_async,
    :cancel_async,
    :stream_configure,
    :attach_hook,
    :detach_hook,
    :subscribe,
    :get_connect_params,
    :get_connect_info,
    :put_private
  ]

  @doc """
  Interprets the `mount/3` clauses for one context. `connected?` selects
  the branch of `if connected?(socket)`.
  """
  @spec mount([Clause.t()], boolean()) :: result()
  def mount(clauses, connected?) do
    clauses
    |> Enum.map(fn clause ->
      sockets = clause.args |> List.last() |> socket_var() |> List.wrap() |> MapSet.new()
      eval(Calls.unpipe(clause.body), %{connected?: connected?}, %{empty() | sockets: sockets})
    end)
    |> join_all(empty())
  end

  @doc """
  The keys the function owning `template` assigns on every path before the
  template renders: those of the clause holding an inline `~H` template,
  or of every clause for a template file. `:open` when a call there may
  assign any key.
  """
  @spec render_keys(Graph.t(), Template.t()) :: {:ok, MapSet.t(atom())} | :open
  def render_keys(%Graph{} = graph, %Template{owner: {module, fun}} = template) do
    clauses =
      case Graph.module(graph, module) do
        %{functions: functions} -> Map.get(functions, {fun, 1}, [])
        nil -> []
      end

    owner_keys(clauses, template)
  end

  def render_keys(_graph, %Template{owner: nil}), do: {:ok, MapSet.new()}

  defp owner_keys(clauses, %Template{origin: :sigil, id: {_file, {line, _column}}}) do
    clauses
    |> Enum.filter(&(&1.line <= line))
    |> Enum.max_by(& &1.line, fn -> nil end)
    |> List.wrap()
    |> render_must()
  end

  defp owner_keys(clauses, %Template{}), do: render_must(clauses)

  defp render_must(clauses) do
    result = mount(clauses, true)
    if result.open?, do: :open, else: {:ok, result.must}
  end

  @doc """
  The keys the source clauses may assign on any path, in either context.
  """
  @spec any_path([Clause.t()]) :: result()
  def any_path(clauses), do: join_all([mount(clauses, true), mount(clauses, false)], empty())

  @doc """
  The keys a compiled hook module's `on_mount/4` may assign, read from its
  expanded AST: every literal key passed to `Phoenix.Component.assign/2,3`
  and the other assigning calls, in `on_mount/4` and in the module's own
  functions it calls or captures (`attach_hook(socket, :uri,
  :handle_params, &set_uri/3)`), transitively. Returns `:unknown` when the
  module cannot be read.
  """
  @spec on_mount_keys(module()) :: {:ok, MapSet.t(atom())} | :unknown
  def on_mount_keys(module) do
    case DebugInfo.definitions(module) do
      {:ok, %DebugInfo.Info{definitions: definitions}} ->
        functions =
          Map.new(definitions, fn {name_arity, _kind, _meta, clauses} -> {name_arity, clauses} end)

        {:ok, reachable_keys(module, functions)}

      {:error, _reason} ->
        :unknown
    end
  end

  # Follow calls and captures of local helpers, including qualified captures
  # such as `&Hook.set_uri/3`, but not qualified calls.
  defp reachable_keys(module, functions) do
    bodies = &for({_meta, _args, _guards, body} <- Map.get(functions, &1, []), do: body)

    next = fn function ->
      for node <- Enum.flat_map(bodies.(function), &Macro.prewalker/1),
          not match?({{:., _, _}, _, _}, node),
          {^module, reference} <- [DebugInfo.reference(node, module)],
          Map.has_key?(functions, reference),
          do: reference
    end

    for function <- Traverse.reachable([{:on_mount, 4}], next),
        body <- bodies.(function),
        key <- expanded_keys(body),
        into: MapSet.new(),
        do: key
  end

  defp empty, do: %Result{}

  # Ignore paths that never render unless every path halts. Use `fallback`
  # when there are no paths.
  defp join_all([], fallback), do: fallback

  defp join_all(states, _fallback) do
    case Enum.reject(states, & &1.halted?) do
      [] -> join_paths(states)
      running -> join_paths(running)
    end
  end

  defp join_paths([first | rest]), do: Enum.reduce(rest, first, &Result.join(&2, &1))

  defp eval({:__block__, _, expressions}, ctx, state),
    do: Enum.reduce(expressions, state, &eval(&1, ctx, &2))

  defp eval({kind, _, [condition, branches]}, ctx, state)
       when kind in [:if, :unless] and is_list(branches) do
    {taken, other} = Connected.branches(kind, Keyword.new(branches))

    # Respect short-circuit evaluation. Join the branches only when the
    # mount context cannot decide the condition.
    state =
      condition
      |> Connected.reachable(ctx.connected?)
      |> Enum.reduce(state, &eval(&1, ctx, &2))

    case Connected.outcome(condition, ctx.connected?) do
      true -> eval(taken, ctx, state)
      false -> eval(other, ctx, state)
      :either -> branch_join(state, [taken, other], ctx)
    end
  end

  defp eval({:case, _, [subject, [do: clauses]]}, ctx, state),
    do: eval(subject, ctx, state) |> branch_join(arrow_bodies(clauses), ctx)

  defp eval({:cond, _, [[do: clauses]]}, ctx, state),
    do: branch_join(state, arrow_bodies(clauses), ctx)

  defp eval({:with, _, args}, ctx, state) do
    {clauses, blocks} = Enum.split_with(args, &(not is_list(&1)))
    state = Enum.reduce(clauses, state, &eval(&1, ctx, &2))

    bodies =
      for block <- blocks, {_key, body} <- block, body <- List.wrap(arrow_or_body(body)), do: body

    # Without `else`, a failing clause skips the body: that path is `nil`.
    else? = Enum.any?(blocks, &Keyword.has_key?(&1, :else))
    branch_join(state, if(else?, do: bodies, else: [nil | bodies]), ctx)
  end

  # `new_socket = assign(socket, ...)` keeps tracking the socket under the
  # new name.
  defp eval({:=, _, [left, right]}, ctx, state) do
    after_right = eval(right, ctx, state)

    case {socket?(right, state), var_name(left)} do
      {true, name} when not is_nil(name) ->
        %{after_right | sockets: MapSet.put(after_right.sockets, name)}

      _other ->
        after_right
    end
  end

  defp eval({closure, _, _}, _ctx, state) when closure in [:fn, :&], do: state

  defp eval({{:., _, [_module, _name]}, _, args} = node, ctx, state) when is_list(args),
    do: call(node, ctx, state)

  # Calling a function held in a variable: `load.(socket)`.
  defp eval({{:., _, [_function]}, _, args}, ctx, state) when is_list(args) do
    after_args = eval(args, ctx, state)
    if Enum.any?(args, &socket?(&1, state)), do: %{after_args | open?: true}, else: after_args
  end

  defp eval({name, _, args} = node, ctx, state) when is_atom(name) and is_list(args),
    do: call(node, ctx, state)

  defp eval({left, right}, ctx, state), do: eval(right, ctx, eval(left, ctx, state))
  defp eval(list, ctx, state) when is_list(list), do: Enum.reduce(list, state, &eval(&1, ctx, &2))
  defp eval(_leaf, _ctx, state), do: state

  # A missing `else` keeps the incoming state, so the `then` branch alone
  # cannot guarantee a new key.
  defp branch_join(state, bodies, ctx) do
    bodies
    |> Enum.map(&eval(&1, ctx, state))
    |> join_all(state)
  end

  defp arrow_bodies(clauses), do: for({:->, _, [_patterns, body]} <- clauses, do: body)

  defp arrow_or_body(body) when is_list(body), do: arrow_bodies(body)
  defp arrow_or_body(body), do: body

  # Count assigning calls even when we lose track of the socket. Missing a
  # write could produce a false report of an unset key. Evaluate only the
  # socket argument of an assigning call: the others compute values, and
  # a helper that reads the socket for one adds no key.
  defp call(node, ctx, state) do
    {name, args} = name_and_args(node)

    cond do
      name in @assigning ->
        assign_keys(args, eval(Enum.take(args, 1), ctx, state))

      Map.has_key?(@fixed, name) ->
        args |> Enum.take(1) |> eval(ctx, state) |> add_keys([Map.fetch!(@fixed, name)])

      name in @halting ->
        %{eval(args, ctx, state) | halted?: true}

      name in @neutral ->
        eval(args, ctx, state)

      Enum.any?(args, &socket?(&1, state)) ->
        socket_call(node, name, args, ctx, state)

      true ->
        eval(args, ctx, state)
    end
  end

  # An unknown function that receives the socket could set any key.
  defp socket_call(node, name, args, ctx, state) do
    cond do
      name == :then -> closures(args, :once, ctx, state)
      kernel?(node) -> closures(args, :maybe, ctx, state)
      true -> %{eval(args, ctx, state) | open?: true}
    end
  end

  # `then/2` runs its closure once. Collection functions may skip it on
  # empty input. Treat closure parameters as possible sockets only inside
  # the closure. A callback held in a variable or built by a call could set
  # any key.
  defp closures(args, runs, ctx, state) do
    evaluated = eval(args, ctx, state)
    [callback | _] = Enum.reverse(args)

    opaque? =
      is_tuple(callback) and closure_clauses(callback) == [] and not socket?(callback, state)

    args
    |> Enum.map(&closure_clauses/1)
    |> Enum.reject(&(&1 == []))
    |> Enum.reduce(%{evaluated | open?: evaluated.open? or opaque?}, fn clauses, acc ->
      inner = %{acc | sockets: MapSet.union(acc.sockets, param_vars(clauses))}
      bodies = arrow_bodies(clauses)
      joined = branch_join(inner, if(runs == :once, do: bodies, else: [nil | bodies]), ctx)
      %{joined | sockets: acc.sockets}
    end)
  end

  # Stands for every argument of a capture, since any could be the socket.
  @captured {:&, [], nil}

  # The clauses of a `fn`, or of the `fn` a capture stands for.
  defp closure_clauses({:fn, _, clauses}), do: clauses

  defp closure_clauses({:&, _, [{:/, _, [{callee, meta, no_args}, arity]}]})
       when is_integer(arity) and no_args in [nil, []] do
    args = List.duplicate(@captured, arity)
    [{:->, [], [args, {callee, meta, args}]}]
  end

  defp closure_clauses({:&, _, [body]}) do
    body =
      Macro.prewalk(body, fn
        {:&, _, [position]} when is_integer(position) -> @captured
        node -> node
      end)

    [{:->, [], [[@captured], body]}]
  end

  defp closure_clauses(_argument), do: []

  defp param_vars(clauses) do
    params = for {:->, _, [params, _body]} <- clauses, do: params

    for {name, _, context} when is_atom(name) and is_atom(context) <- Macro.prewalker(params),
        into: MapSet.new(),
        do: name
  end

  defp name_and_args({{:., _, [_module, name]}, _, args}), do: {name, args}
  defp name_and_args({name, _, args}), do: {name, args}

  defp kernel?({{:., _, [{:__aliases__, _, [module]}, _name]}, _, _args}),
    do: module in [:Enum, :Map, :Keyword, :List, :String, :Logger]

  defp kernel?(_node), do: false

  # A key argument that names no literal key (a map or a variable) could
  # name any key.
  defp assign_keys(args, state) do
    case literal_keys(args) do
      [] -> %{state | open?: true}
      keys -> add_keys(state, keys)
    end
  end

  defp add_keys(state, keys),
    do: %{state | may: Enum.into(keys, state.may), must: Enum.into(keys, state.must)}

  defp socket?({name, _, context}, state) when is_atom(name) and is_atom(context),
    do: MapSet.member?(state.sockets, name)

  defp socket?({{:., _, [_module, _name]}, _, [first | _]}, state), do: socket?(first, state)
  defp socket?({name, _, [first | _]}, state) when is_atom(name), do: socket?(first, state)
  defp socket?(_expr, _state), do: false

  defp var_name({name, _, context}) when is_atom(name) and is_atom(context), do: name
  defp var_name(_pattern), do: nil

  defp socket_var({:=, _, [left, right]}), do: socket_var(left) || socket_var(right)
  defp socket_var({name, _, context}) when is_atom(name) and is_atom(context), do: name
  defp socket_var(_pattern), do: nil

  # ── Expanded AST (hook modules) ──

  defp expanded_keys(body) do
    for {{:., _, [module, name]}, _, args} <- Macro.prewalker(body),
        module in [Phoenix.Component, Phoenix.LiveView] and name in @assigning and is_list(args),
        key <- literal_keys(args),
        do: key
  end

  @doc """
  The keys an assigning call's key argument names: a literal atom, the keys
  of a keyword list, or the atoms of a list (`assign_async/3`). A map or
  variable names none.

  `args` starts with the socket or assigns, so rewrite pipes first with
  `Soundcheck.Analysis.Calls.unpipe/1`. The arguments after the key are
  values: the `:short` of `assign(socket, key, :short)` names no key.
  """
  @spec literal_keys([Macro.t()]) :: [atom()]
  def literal_keys([_socket, key | _values]), do: key_argument(key)
  def literal_keys(_args), do: []

  defp key_argument(key) when is_atom(key) and not is_nil(key) and not is_boolean(key), do: [key]
  defp key_argument([{key, _value} | _] = keyword) when is_atom(key), do: Keyword.keys(keyword)
  defp key_argument([key | _] = list) when is_atom(key), do: Enum.filter(list, &is_atom/1)
  defp key_argument(_other), do: []
end
