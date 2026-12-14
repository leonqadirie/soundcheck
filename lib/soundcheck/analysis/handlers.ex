defmodule Soundcheck.Analysis.Handlers do
  @moduledoc false
  # Read expanded callbacks so macro-generated handlers count. A lifecycle
  # hook can also handle a message; `AttachHooks` finds those.
  #
  # Expansion turns prefix matches into bitstrings and literal membership
  # guards into chains of `:erlang.orelse` comparisons. LiveView expands
  # `start_async/3` to `Phoenix.LiveView.Async.start_async/4`.

  alias Soundcheck.Analysis.AttachHooks
  alias Soundcheck.Beam.DebugInfo
  alias Soundcheck.Graph.RouteHooks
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
    # An empty `open_reasons` list means we can rule out handlers beyond the
    # known patterns.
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
    # Macro expansion can lose the column of a `start_async` call.
    # `LiveModules.span/2` recovers it from source.
    @enforce_keys [:message, :line, :call]
    defstruct [:message, :line, :column, :call]

    @type t :: %__MODULE__{
            message: Soundcheck.Analysis.Handlers.message(),
            line: pos_integer(),
            column: pos_integer() | nil,
            call: String.t()
          }
  end

  @type handler_set :: HandlerSet.t()

  @stages %{handle_event: 3, handle_info: 2, handle_async: 3}

  @doc """
  Returns the handler set for `stage` (`:handle_event`, `:handle_info`, or
  `:handle_async`) of `module`, or `{:error, reason}` when the module cannot
  be read. `route_hooks` are the `live_session` hooks of the project's
  live routes (`MountHooks.route_hooks/1`), which may attach handlers.

  The clause patterns are memoized per module and stage.
  """
  @spec handler_set(module(), atom(), RouteHooks.t()) ::
          {:ok, handler_set()} | {:error, DebugInfo.error()}
  def handler_set(module, stage, route_hooks) when is_map_key(@stages, stage) do
    with {:ok, patterns} <- patterns(module, stage) do
      {:ok, HandlerSet.new(patterns, AttachHooks.reasons(module, stage, route_hooks))}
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

  # A chain of `var =:= "literal"` alternatives limits the event names. For
  # other guards, assume any name could match.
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

  # Macro-generated calls can carry another file's location. Keep only calls
  # we can place in this module's source.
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
