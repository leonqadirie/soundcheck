defmodule Soundcheck.Analysis.AssignUse do
  @moduledoc false
  # Track literal assign writes against reads in callbacks, templates and
  # layouts. Follow the socket into project helpers through pipes and
  # arguments named `socket`.
  #
  # Passing the whole assigns map to unknown code opens the read set: any
  # key could be in use. For `<Layouts.app {assigns}>` we can count the
  # layout's actual reads instead.

  alias Soundcheck.Analysis.Calls
  alias Soundcheck.Analysis.Components
  alias Soundcheck.Elixir.ModuleIndex.Entry
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Reads
  alias Soundcheck.Heex.Walker

  defmodule Write do
    @moduledoc false
    # One literal-key write to the socket. `value` is the written
    # expression, `nil` for `assign_async/3`.
    @enforce_keys [:key, :call, :value, :line, :column]
    defstruct [:key, :call, :value, :line, :column]

    @type t :: %__MODULE__{
            key: atom(),
            call: :assign | :assign_new | :update | :assign_async,
            value: Macro.t() | nil,
            line: pos_integer(),
            column: pos_integer()
          }
  end

  defmodule ReadSet do
    @moduledoc false
    # Keep code and template reads separate. An open set cannot prove that a
    # key goes unread.
    @enforce_keys [:code, :template, :open?]
    defstruct [:code, :template, :open?]

    @type t :: %__MODULE__{code: MapSet.t(atom()), template: [atom()], open?: boolean()}
  end

  @type write :: Write.t()
  @type reads :: ReadSet.t()
  @type layout_reads :: {[atom()], boolean()}

  @writers [:assign, :assign_new, :update, :assign_async]

  # `Phoenix.Component.assign/3` and `Phoenix.LiveView.update/3` write
  # assigns; `Keyword.update/4` and `Map.update/4` do not.
  @writer_modules [Phoenix.Component, Phoenix.LiveView]
  @map_readers [:get, :fetch, :fetch!, :has_key?]

  @helper_depth 4

  @doc """
  Every literal-key write to the socket in `entry`'s functions, in source
  order. Function components defined in the module write their own
  assigns, so their writes are left out.
  """
  @spec writes(Entry.t()) :: [write()]
  def writes(%Entry{functions: functions, aliases: aliases}) do
    writes =
      for {{name, arity}, clauses} <- functions,
          clause <- clauses,
          not component?(name, arity, clause),
          write <- body_writes(clause.body, aliases),
          do: write

    Enum.sort_by(writes, &{&1.line, &1.column})
  end

  @doc """
  The keys the layout modules' templates read (one entry per read), and
  whether some use of the assigns map there could read any key. Every
  module shares them, so rules compute them once per graph and pass them
  to `reads/3`.
  """
  @spec layout_reads(Graph.t()) :: layout_reads()
  def layout_reads(%Graph{} = graph) do
    for(%Entry{name: name} <- graph.modules, layout?(name), uniq: true, do: name)
    |> Enum.flat_map(&Graph.templates_of(graph, &1))
    |> template_reads()
  end

  @doc """
  The keys `entry` reads in code, the keys its templates and the layouts
  read (one entry per read), and whether some use of the assigns map could
  read any key. `layout_reads` comes from `layout_reads/1`.
  """
  @spec reads(Graph.t(), Entry.t(), layout_reads()) :: reads()
  def reads(%Graph{} = graph, %Entry{} = entry, {layout_keys, layout_open?}) do
    {code, code_open?} = code_reads(entry)
    {template_keys, template_open?} = template_reads(templates(graph, entry))

    %ReadSet{
      code: MapSet.union(code, helper_reads(graph, entry)),
      template: template_keys ++ layout_keys,
      open?: code_open? or template_open? or layout_open?
    }
  end

  @doc "The keys `entry`'s templates iterate directly with `:for={x <- @key}`."
  @spec for_sources(Graph.t(), Entry.t()) :: MapSet.t(atom())
  def for_sources(%Graph{} = graph, %Entry{} = entry) do
    for template <- templates(graph, entry),
        %Node.Element{attrs: attrs} <- Walker.elements(template.root),
        %Node.Attr{name: ":for", value: {:expr, {:<-, _, [_pattern, source]}, _, _}} <- attrs,
        {:@, _, [{key, _, context}]} <- [source],
        is_atom(key) and is_atom(context),
        into: MapSet.new(),
        do: key
  end

  @doc "The keys `mount/3` returns as `temporary_assigns`."
  @spec temporary(Entry.t()) :: MapSet.t(atom())
  def temporary(%Entry{functions: functions}) do
    for clause <- Map.get(functions, {:mount, 3}, []),
        {:ok, _socket, opts} <- returns(clause.body),
        Keyword.keyword?(opts),
        temporary = Keyword.get(opts, :temporary_assigns, []),
        Keyword.keyword?(temporary),
        {key, _default} <- temporary,
        into: MapSet.new(),
        do: key
  end

  defp returns({:__block__, _, statements}), do: statements |> List.last() |> List.wrap()
  defp returns({:{}, _, [:ok, socket, opts]}), do: [{:ok, socket, opts}]
  defp returns(_body), do: []

  defp templates(graph, %Entry{name: name}),
    do: Enum.uniq(Graph.templates_of(graph, name) ++ Components.render_templates(graph, name))

  defp layout?(name) when is_atom(name) and not is_nil(name), do: inspect(name) =~ ~r/Layouts?$/

  defp layout?(_name), do: false

  defp body_writes(body, aliases) do
    {_ast, writes} =
      body
      |> Calls.unpipe()
      |> Macro.prewalk([], fn
        {:fn, _, _clauses} = node, acc ->
          {node, acc}

        {name, meta, args} = node, acc when name in @writers and is_list(args) ->
          {node, Enum.reverse(write_keys(name, args, meta), acc)}

        {{:., _, [module, name]}, meta, args} = node, acc when name in @writers ->
          if Calls.module?(module, aliases, @writer_modules),
            do: {node, Enum.reverse(write_keys(name, args, meta), acc)},
            else: {node, acc}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(writes)
  end

  # `args` starts with the socket. `assign(assigns, ...)` writes a
  # component's assigns, not the socket's.
  defp write_keys(_call, [{:assigns, _, context} | _args], _meta) when is_atom(context), do: []

  defp write_keys(call, [_socket, key, value | _], meta) when is_atom(key),
    do: [write(call, key, value, meta)]

  defp write_keys(:assign_async, [_socket, keys | _], meta) when is_list(keys),
    do: for(key <- keys, is_atom(key), do: write(:assign_async, key, nil, meta))

  defp write_keys(call, [_socket, [{key, _} | _] = keyword], meta) when is_atom(key),
    do: for({key, value} <- keyword, do: write(call, key, value, meta))

  defp write_keys(_call, _args, _meta), do: []

  defp write(call, key, value, meta),
    do: %Write{key: key, call: call, value: value, line: meta[:line], column: meta[:column]}

  defp code_reads(%Entry{functions: functions}) do
    for {{name, arity}, clauses} <- functions,
        clause <- clauses,
        not component?(name, arity, clause),
        reduce: {MapSet.new(), false} do
      {keys, open?} ->
        {head_keys, _open?} = walk(clause.args, true)
        {body_keys, body_open?} = walk(clause.body, false)
        {keys |> MapSet.union(head_keys) |> MapSet.union(body_keys), open? or body_open?}
    end
  end

  # Follow helpers across module boundaries while they keep passing the
  # socket.
  defp helper_reads(graph, entry) do
    calls =
      for {_name_arity, clauses} <- entry.functions,
          clause <- clauses,
          {target, _key} = call <- socket_calls(clause.body, entry, graph),
          target.name != entry.name,
          do: call

    follow_helpers(calls, graph, MapSet.new(), @helper_depth, MapSet.new())
  end

  defp follow_helpers([], _graph, _seen, _depth, keys), do: keys
  defp follow_helpers(_calls, _graph, _seen, 0, keys), do: keys

  defp follow_helpers(calls, graph, seen, depth, keys) do
    fresh = calls |> Enum.uniq_by(&helper_id/1) |> Enum.reject(&(helper_id(&1) in seen))
    seen = Enum.into(fresh, seen, &helper_id/1)

    {keys, next} =
      Enum.reduce(fresh, {keys, []}, fn {helper, key}, {keys, next} ->
        clauses = Map.fetch!(helper.functions, key)
        keys = Enum.reduce(clauses, keys, &MapSet.union(&2, clause_keys(&1)))
        {keys, [Enum.flat_map(clauses, &socket_calls(&1.body, helper, graph)) | next]}
      end)

    follow_helpers(Enum.concat(next), graph, seen, depth - 1, keys)
  end

  defp helper_id({%Entry{name: name}, key}), do: {name, key}

  defp clause_keys(clause) do
    {head_keys, _open?} = walk(clause.args, true)
    {body_keys, _open?} = walk(clause.body, false)
    MapSet.union(head_keys, body_keys)
  end

  # Treat a piped value or an argument named `socket` as a possible socket.
  defp socket_calls(body, entry, graph) do
    for node <- Macro.prewalker(body),
        call <- socket_call(node),
        callee = Calls.callee(call, entry),
        {:ok, target, key} <- [Calls.resolve(callee, entry, graph)],
        do: {target, key}
  end

  defp socket_call({:|>, _, [value, {name, meta, args}]}) when is_list(args),
    do: [{name, meta, [value | args]}]

  defp socket_call({_name, _meta, args} = call) when is_list(args),
    do: if(Enum.any?(args, &socket_var?/1), do: [call], else: [])

  defp socket_call(_node), do: []

  defp socket_var?({:socket, _meta, context}) when is_atom(context), do: true
  defp socket_var?(_node), do: false

  # Function components defined in the module read their own assigns.
  defp component?(:render, 1, _clause), do: false
  defp component?(_name, 1, %{args: [{:assigns, _, context}]}) when is_atom(context), do: true
  defp component?(_name, _arity, _clause), do: false

  defp template_reads(templates) do
    keys = for template <- templates, read <- Reads.assigns(template), do: read.key

    {walked, open?} =
      Enum.map_reduce(templates, false, fn template, open? ->
        {walked, walked_open?} =
          template |> Reads.expressions() |> Kernel.--(layout_spreads(template)) |> walk(false)

        {walked, open? or walked_open?}
      end)

    {keys ++ Enum.concat(walked), open?}
  end

  # `<Layouts.app {assigns}>` hands every assign to a layout component, whose
  # template reads count already.
  defp layout_spreads(template) do
    for %Node.Element{tag: tag, attrs: attrs} <- Walker.elements(template.root),
        tag =~ ~r/(^|\.)Layouts?\.\w+$/,
        %Node.Attr{name: :root, value: {:expr, ast, _source, _span}} <- attrs,
        do: ast
  end

  # In a head, `assigns` binds a name; only a nested map pattern reads keys.
  # Stop at a matched read so `assigns.key` does not also count as passing
  # the whole map.
  defp walk(ast, head?) do
    {_ast, acc} =
      Macro.prewalk(ast, {MapSet.new(), false}, fn node, {keys, open?} ->
        case read(node) do
          {:keys, read_keys} -> {nil, {Enum.into(read_keys, keys), open?}}
          :open when not head? -> {nil, {keys, true}}
          _other -> {node, {keys, open?}}
        end
      end)

    acc
  end

  defp read({:assigns, {:%{}, _, pairs}}), do: {:keys, map_keys(pairs)}

  defp read(node) do
    case access(node) do
      {base, keys} -> if assigns?(base), do: {:keys, keys}, else: open(node)
      nil -> open(node)
    end
  end

  defp open(node), do: if(assigns?(node), do: :open)

  defp access({{:., _, [base, key]}, _, []}) when is_atom(key), do: {base, [key]}

  defp access({{:., _, [Access, :get]}, _, [base, key | _]}) when is_atom(key), do: {base, [key]}

  defp access({{:., _, [{:__aliases__, _, [:Map]}, fun]}, _, [base, key | _]})
       when fun in @map_readers and is_atom(key), do: {base, [key]}

  defp access({:=, _, [{:%{}, _, pairs}, base]}), do: {base, map_keys(pairs)}
  defp access(_node), do: nil

  defp map_keys(pairs), do: for({key, _value} <- pairs, is_atom(key), do: key)

  defp assigns?({:assigns, _, context}) when is_atom(context), do: true
  defp assigns?({{:., _, [_socket, :assigns]}, _, []}), do: true
  defp assigns?(_node), do: false
end
