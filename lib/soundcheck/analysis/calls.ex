defmodule Soundcheck.Analysis.Calls do
  @moduledoc false
  # `remote/3` skips closures that may run later, such as the function in
  # `assign_async/3`. Count inline callbacks in `then`, `tap` and collection
  # operations.

  alias Soundcheck.Analysis.Connected
  alias Soundcheck.Elixir.ModuleIndex.Entry
  alias Soundcheck.Elixir.Scope
  alias Soundcheck.Graph

  defmodule Call do
    @moduledoc false
    # One remote call. `module` and `qualified` (`"MyApp.Repo.all"`) are `nil`
    # when the module is dynamic; `written` is the call as the source spells
    # it, and `start` is the position of its module.
    @enforce_keys [:qualified, :module, :fun, :written, :start, :arity]
    defstruct [:qualified, :module, :fun, :written, :start, :arity]

    @type t :: %__MODULE__{
            qualified: String.t() | nil,
            module: module() | nil,
            fun: atom(),
            written: String.t(),
            start: Soundcheck.Span.position(),
            arity: non_neg_integer()
          }
  end

  @type call :: Call.t()

  @typedoc """
  The function a call names, as written. `module` is `nil` when the call
  computes its module at run time.
  """
  @type callee :: {:remote, module() | nil, atom(), arity()} | {:local, atom(), arity()}

  @type resolution ::
          {:ok, Entry.t(), {atom(), arity()}}
          | {:error, :dynamic | :undefined | {:outside, module()}}

  @doc """
  The remote calls in `body`, in source order. `aliases` expands module
  aliases. For a `mount/3` body, `runs` keeps the calls that each listed run
  can reach: `[false]` for the disconnected one, `[false, true]` for calls
  that run in both.
  """
  @spec remote(Macro.t(), %{atom() => module()}, [boolean()]) :: [call()]
  def remote(body, aliases, runs \\ []) do
    reached =
      for connected? <- runs do
        for call <- body |> Connected.prune(connected?) |> collect([]),
            into: MapSet.new(),
            do: position(call)
      end

    for call <- body |> collect([]) |> Enum.reverse(),
        Enum.all?(reached, &(position(call) in &1)),
        do: describe(call, aliases)
  end

  defp position({_callee, meta, _args}), do: {meta[:line], meta[:column]}

  @doc """
  Calls to a function in `names`, in source order, as `{name, meta, args}`.
  Matches local calls and remote calls through a module that `:remote`
  allows: a list of modules (default `[Phoenix.LiveView]`), which
  `module?/3` matches with the `:aliases` option, or `:any`. Unlike
  `remote/3`, it walks into closures.
  """
  @spec named(Macro.t(), [atom()], keyword()) :: [{atom(), keyword(), [Macro.t()]}]
  def named(ast, names, opts \\ []) do
    remote = Keyword.get(opts, :remote, [Phoenix.LiveView])
    aliases = Keyword.get(opts, :aliases, %{})

    ast
    |> Macro.prewalker()
    |> Enum.flat_map(fn
      {name, meta, args} when is_atom(name) and is_list(args) ->
        if name in names, do: [{name, meta, args}], else: []

      {{:., _, [module, name]}, meta, args} when is_atom(name) and is_list(args) ->
        if name in names and (remote == :any or module?(module, aliases, remote)),
          do: [{name, meta, args}],
          else: []

      _node ->
        []
    end)
  end

  @doc """
  Rewrites every pipe in `ast` into the call it makes: `left |> fun(args)`
  becomes `fun(left, args)`. The call keeps its metadata, so its position
  still points at the function name. A pipe into anything but a call stays
  a pipe.
  """
  @spec unpipe(Macro.t()) :: Macro.t()
  def unpipe(ast), do: Macro.prewalk(ast, &unpipe_node/1)

  defp unpipe_node({:|>, _, [left, {fun, meta, args}]}) when is_list(args),
    do: {fun, meta, [left | args]}

  defp unpipe_node(node), do: node

  @doc """
  The function the call `node` names, or `nil` when `node` calls no named
  function: a field read (`socket.assigns`), an operator, a special form, or
  no call at all. `entry`'s aliases and `__MODULE__` expand a remote call's
  module. Unpipe first (`unpipe/1`) so the arity counts the piped argument.
  """
  @spec callee(Macro.t(), Entry.t()) :: callee() | nil
  def callee({{:., _, [module, fun]}, meta, args}, %Entry{} = entry)
      when is_atom(fun) and is_list(args) do
    if !(args == [] and meta[:no_parens]),
      do: {:remote, module_of(module, entry), fun, length(args)}
  end

  def callee({fun, _meta, args}, %Entry{}) when is_atom(fun) and is_list(args) do
    arity = length(args)

    if !(Macro.special_form?(fun, arity) or Macro.operator?(fun, arity) or fun in [:fn, :->, :\\]),
      do: {:local, fun, arity}
  end

  def callee(_node, %Entry{}), do: nil

  defp module_of(module, _entry) when is_atom(module), do: module
  defp module_of({:__MODULE__, _, context}, entry) when is_atom(context), do: entry.name

  defp module_of({:__aliases__, _, _} = ast, entry) do
    case Scope.expand(ast, entry.aliases) do
      module when is_atom(module) -> module
      _dynamic -> nil
    end
  end

  defp module_of(_dynamic, _entry), do: nil

  @doc """
  The project function `callee` reaches from `entry`: its module's entry and
  its `{fun, arity}` key, counting default arguments. A local call resolves
  in `entry`, then in the project modules `entry` imports.

  Errors: `:dynamic` when the call computes its module at run time,
  `{:outside, module}` when the project does not define the module, and
  `:undefined` when the project module, or `entry` and its imports for a
  local call, defines no such function. An undefined local call comes from a
  dependency's import or a `use` macro.
  """
  @spec resolve(callee(), Entry.t(), Graph.t()) :: resolution()
  def resolve({:remote, nil, _fun, _arity}, %Entry{}, _graph), do: {:error, :dynamic}

  def resolve({:remote, module, fun, arity}, %Entry{}, graph) do
    case Graph.module(graph, module) do
      nil -> {:error, {:outside, module}}
      target -> defined(target, fun, arity) || {:error, :undefined}
    end
  end

  def resolve({:local, fun, arity}, %Entry{} = entry, graph) do
    imported =
      for module <- entry.imports,
          is_atom(module),
          target = Graph.module(graph, module),
          do: target

    Enum.find_value([entry | imported], {:error, :undefined}, &defined(&1, fun, arity))
  end

  defp defined(%Entry{} = target, fun, arity) do
    if key = function_key(target, fun, arity), do: {:ok, target, key}
  end

  # Prefer an exact arity before considering longer heads with default
  # arguments.
  defp function_key(%Entry{functions: functions}, fun, arity)
       when is_map_key(functions, {fun, arity}), do: {fun, arity}

  defp function_key(%Entry{functions: functions}, fun, arity) do
    Enum.find_value(functions, fn
      {{^fun, full} = key, [clause | _]} when full > arity ->
        if Enum.count(clause.args, &match?({:\\, _, _}, &1)) >= full - arity, do: key

      _function ->
        nil
    end)
  end

  @doc """
  True when `module_ast` names one of `modules`. `aliases` expand it.

  A module's last segment alone (`JS` for `Phoenix.LiveView.JS`) names the
  module too when `aliases` holds no alias under that segment: a `use`
  macro then aliases the module where the source does not show it.
  """
  @spec module?(Macro.t(), %{atom() => module()}, [module()]) :: boolean()
  def module?({:__aliases__, _, [name]}, aliases, modules)
      when is_atom(name) and not is_map_key(aliases, name) do
    written = Atom.to_string(name)
    Enum.any?(modules, &(&1 |> Module.split() |> List.last() == written))
  end

  def module?(module_ast, aliases, modules), do: Scope.expand(module_ast, aliases) in modules

  defp describe({{:., _, [module_ast, fun]}, meta, args}, aliases) do
    module = if is_atom(module_ast), do: module_ast, else: Scope.expand(module_ast, aliases)
    module = if is_atom(module), do: module

    %Call{
      qualified: module && "#{inspect(module)}.#{fun}",
      module: module,
      fun: fun,
      written: "#{written_module(module_ast)}.#{fun}",
      start: start(module_ast, meta),
      arity: length(args)
    }
  end

  defp written_module(atom) when is_atom(atom), do: inspect(atom)
  defp written_module(ast), do: Macro.to_string(ast)

  # A remote call's own metadata points at the function name; the written
  # call starts at the module alias.
  defp start({:__aliases__, alias_meta, _segments}, meta),
    do: {alias_meta[:line] || meta[:line], alias_meta[:column] || meta[:column]}

  # An Erlang module call (`:timer.sleep`) has no alias metadata; the module
  # sits right before the function name.
  defp start(module, meta) when is_atom(module),
    do: {meta[:line], meta[:column] - Soundcheck.Columns.count(inspect(module)) - 1}

  defp start(_module, meta), do: {meta[:line], meta[:column]}

  defp collect({:fn, _, _clauses}, acc), do: acc

  defp collect({{:., _, [module, fun]}, _meta, args} = call, acc)
       when is_atom(fun) and is_list(args),
       do: collect(if(eager_module?(module), do: inline_closures(args), else: args), [call | acc])

  defp collect({name, _, args}, acc) when name in [:then, :tap] and is_list(args),
    do: collect(inline_closures(args), acc)

  defp collect({form, _, args}, acc) when is_list(args), do: collect(args, collect(form, acc))
  defp collect({left, right}, acc), do: collect(right, collect(left, acc))
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_leaf, acc), do: acc

  # Modules whose functions call a closure argument before they return.
  defp eager_module?({:__aliases__, _, [module]}), do: module in [:Enum, :Map, :Keyword, :List]
  defp eager_module?(_module), do: false

  defp inline_closures(args) do
    Enum.map(args, fn
      {:fn, _, clauses} -> for {:->, _, [_params, body]} <- clauses, do: body
      arg -> arg
    end)
  end
end
