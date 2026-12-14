defmodule Soundcheck.Analysis.SocketNames do
  @moduledoc false
  # Streams and uploads share the same contract. Look for literal names in
  # the module's calls and render template, but follow project helpers for
  # definitions: a helper can register a name on the caller's socket.

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Analysis.Calls
  alias Soundcheck.Analysis.Components
  alias Soundcheck.Analysis.Suggest
  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Elixir.ModuleIndex.Entry
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Reads
  alias Soundcheck.Heex.Template
  alias Soundcheck.Span

  defmodule Spec do
    @moduledoc false
    @enforce_keys [:assign, :defining, :using]
    defstruct [:assign, :defining, :using]

    @type t :: %__MODULE__{assign: atom(), defining: [atom()], using: [atom()]}
  end

  @type spec :: Spec.t()

  defmodule Undefined do
    @moduledoc false
    # A use of a name the module does not define. `defined` lists the names it
    # does define, sorted; `anchor` is where Credo reports the use.
    @enforce_keys [:entry, :name, :defined, :span, :anchor]
    defstruct [:entry, :name, :defined, :span, :anchor]

    @type t :: %__MODULE__{
            entry: Entry.t(),
            name: atom(),
            defined: [atom()],
            span: Span.t(),
            anchor: Span.t()
          }
  end

  @type undefined :: Undefined.t()

  @doc """
  Every use of a name the module does not define, sorted by position.

  The module's definitions include those in the project functions it
  calls. The module is skipped when it and its helpers define no name,
  when any of them names one dynamically, or when it hands its socket to a
  function outside the project and Phoenix, which may define names the
  analysis cannot see.
  """
  @spec undefined(Graph.t(), spec()) :: [undefined()]
  def undefined(%Graph{} = graph, %Spec{} = spec) do
    live =
      for %Entry{kind: kind} = entry <- graph.modules,
          kind in [:live_view, :live_component],
          do: entry

    {undefined, _summaries} =
      Enum.flat_map_reduce(live, %{}, &undefined_in(graph, &1, spec, &2))

    Enum.sort_by(undefined, &{&1.span.file, &1.span.start})
  end

  # Skip the helper walk until a use needs a definition.
  defp undefined_in(graph, entry, spec, summaries) do
    case uses(graph, entry, calls(entry, spec.using), spec) do
      [] ->
        {[], summaries}

      uses ->
        {defined, summaries} = defined(graph, entry, spec.defining, summaries)
        {undefined_uses(entry, uses, defined), summaries}
    end
  end

  defp undefined_uses(_entry, _uses, :error), do: []

  defp undefined_uses(entry, uses, {:ok, defined}) do
    for {name, span, anchor} <- uses, name not in defined do
      %Undefined{
        entry: entry,
        name: name,
        defined: Enum.sort(defined),
        span: span,
        anchor: anchor
      }
    end
  end

  @doc "A \"Did you mean\" hint naming the defined name closest to `name`, or `nil`."
  @spec suggestion(atom(), [atom()]) :: String.t() | nil
  def suggestion(name, defined) do
    case Suggest.closest(Atom.to_string(name), Enum.map(defined, &Atom.to_string/1)) do
      nil -> nil
      closest -> "Did you mean :#{closest}?"
    end
  end

  defp defined(graph, entry, defining, summaries) do
    starts = for key <- Map.keys(entry.functions), do: {entry, key}
    visited = MapSet.new(starts, fn {entry, key} -> {entry.name, key} end)

    case reach(starts, graph, defining, [], visited, summaries) do
      {{:ok, []}, summaries} ->
        {:error, summaries}

      {{:ok, names}, summaries} ->
        if Enum.all?(names, &is_atom/1),
          do: {{:ok, Enum.uniq(names)}, summaries},
          else: {:error, summaries}

      {:error, summaries} ->
        {:error, summaries}
    end
  end

  # Mark functions visited when queuing them so cycles terminate. Stop if
  # the socket reaches code we cannot inspect.
  #
  # Share summaries across views. Key them by file and `defmodule` position
  # because one file can define the same module name twice.

  defp reach([], _graph, _defining, names, _visited, summaries), do: {{:ok, names}, summaries}

  defp reach([{entry, key} | pending], graph, defining, names, visited, summaries) do
    {summary, summaries} = summary(summaries, graph, entry, key, defining)

    if summary.unresolved? do
      {:error, summaries}
    else
      {pending, visited} = Enum.reduce(summary.callees, {pending, visited}, &enqueue/2)
      reach(pending, graph, defining, summary.names ++ names, visited, summaries)
    end
  end

  defp enqueue({target, key} = callee, {pending, visited}) do
    id = {target.name, key}

    if MapSet.member?(visited, id),
      do: {pending, visited},
      else: {[callee | pending], MapSet.put(visited, id)}
  end

  defp summary(summaries, graph, entry, key, defining) do
    id = {entry.file, entry.span.start, key}

    case summaries do
      %{^id => summary} ->
        {summary, summaries}

      _unread ->
        summary = summarize(graph, entry, Map.fetch!(entry.functions, key), defining)
        {summary, Map.put(summaries, id, summary)}
    end
  end

  defp summarize(graph, entry, clauses, defining) do
    steps =
      clauses
      |> Enum.flat_map(&sites(&1.body, entry))
      |> Enum.uniq()
      |> Enum.map(&resolve(graph, entry, &1))

    %{
      names:
        for(
          clause <- clauses,
          {_fun, name, _meta} <- body_calls(clause.body, defining, entry),
          do: name
        ),
      callees: for({:ok, target, key} <- steps, do: {target, key}),
      unresolved?: :unresolved in steps
    }
  end

  # An unresolved socket call may define a name. Ignore unknown local calls
  # that Phoenix or a `use` macro could supply.
  defp resolve(graph, entry, {callee, socket?}) do
    case {Calls.resolve(callee, entry, graph), callee} do
      {{:ok, target, key}, _callee} ->
        {:ok, target, key}

      {_error, {:local, _fun, _arity}} ->
        :ignore

      {_error, _remote} when not socket? ->
        :ignore

      {{:error, {:outside, module}}, _remote} ->
        if library?(module), do: :ignore, else: :unresolved

      {_error, _remote} ->
        :unresolved
    end
  end

  # Assume Phoenix and standard library calls add no hidden definitions.
  defp library?(module) do
    String.starts_with?(Atom.to_string(module), "Elixir.Phoenix.") or
      match?(
        {:ok, app} when app in [:elixir, :stdlib, :kernel],
        :application.get_application(module)
      )
  end

  # Count the piped argument in the arity. Follow a socket through call
  # chains that start with `socket`.
  defp sites(body, entry) do
    body
    |> Calls.unpipe()
    |> Macro.prewalker()
    |> Enum.flat_map(&site(&1, entry))
  end

  defp site({_fun, _meta, args} = node, entry) when is_list(args) do
    case Calls.callee(node, entry) do
      nil -> []
      callee -> [{callee, Enum.any?(args, &socket?/1)}]
    end
  end

  defp site(_node, _entry), do: []

  defp special?(fun, arity),
    do: Macro.special_form?(fun, arity) or Macro.operator?(fun, arity) or fun in [:fn, :->, :\\]

  defp socket?({:socket, _, context}) when is_atom(context), do: true

  defp socket?({{:., _, [_module, fun]}, meta, [first | _]}) when is_atom(fun),
    do: not Keyword.get(meta, :no_parens, false) and socket?(first)

  defp socket?({fun, _, [first | _]}) when is_atom(fun),
    do: not special?(fun, 1) and socket?(first)

  defp socket?(_arg), do: false

  defp uses(graph, entry, calls, spec) do
    reads =
      for template <- Components.render_templates(graph, entry.name),
          {name, span} <- reads(template, spec.assign),
          do: {name, span, Anchors.for_template(graph, template, span)}

    used =
      for {function, name, meta} <- calls,
          function in spec.using,
          is_atom(name) do
        span = Span.covering(entry.file, meta, Atom.to_string(function))
        {name, span, span}
      end

    reads ++ used
  end

  defp reads(%Template{file: file} = template, assign) do
    for ast <- Reads.expressions(template),
        node <- Macro.prewalker(ast),
        read <- collect_read(node, assign, file),
        do: read
  end

  defp collect_read({{:., _, [{:@, meta, [{assign, _, context}]}, name]}, _, []}, assign, file)
       when is_atom(context) and is_atom(name),
       do: [{name, Span.covering(file, meta, "@#{assign}.#{name}")}]

  defp collect_read(
         {{:., _, [Access, :get]}, _, [{:@, meta, [{assign, _, context}]}, name]},
         assign,
         file
       )
       when is_atom(context) and is_atom(name),
       do: [{name, Span.covering(file, meta, "@#{assign}[:#{name}]")}]

  defp collect_read(_node, _assign, _file), do: []

  # `{function, name, meta}` for every call to `functions` in the module's
  # functions; a name that is not a literal atom comes back as
  # `{:dynamic}`.
  defp calls(entry, functions) do
    for clause <- ModuleIndex.clauses(entry),
        call <- body_calls(clause.body, functions, entry),
        do: call
  end

  defp body_calls(body, functions, entry) do
    for {function, meta, args} <- Calls.named(body, functions, aliases: entry.aliases),
        call <- call(function, meta, args),
        do: call
  end

  defp call(function, meta, [name | _]) when is_atom(name) and not is_nil(name),
    do: [{function, name, meta}]

  defp call(function, meta, [_socket, name | _]) when is_atom(name) and not is_nil(name),
    do: [{function, name, meta}]

  defp call(function, meta, [_first, _second | _]), do: [{function, {:dynamic}, meta}]
  defp call(_function, _meta, _args), do: []
end
