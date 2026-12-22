defmodule Soundcheck.JS.Extractor do
  @moduledoc false
  # Recognize LiveSocket options, object bindings and hook events without
  # evaluating JavaScript. Treat unfamiliar values as opaque.

  alias Soundcheck.JS.Lexer
  alias Soundcheck.LineIndex
  alias Soundcheck.Span

  @type ref ::
          {:object, non_neg_integer()}
          | {:ident, String.t()}
          | {:options, {:ident, String.t()} | :other}
          | :other

  @type event :: {:literal, String.t()} | :dynamic

  defmodule Push do
    @moduledoc false
    # Use the byte offset to associate a push with its enclosing hook
    # object.
    @enforce_keys [:kind, :event, :target, :offset, :span]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            kind: :push_event | :push_event_to,
            event: Soundcheck.JS.Extractor.event(),
            target: :view | :self_el | {:selector, String.t()} | :dynamic,
            offset: non_neg_integer(),
            span: Soundcheck.Span.t()
          }
  end

  defmodule Handle do
    @moduledoc false
    # A `handleEvent` call. `offset` is the byte offset of the call.
    @enforce_keys [:event, :offset, :span]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            event: Soundcheck.JS.Extractor.event(),
            offset: non_neg_integer(),
            span: Soundcheck.Span.t()
          }
  end

  defmodule Object do
    @moduledoc false
    # An object literal, keyed in `Facts.objects` by the byte offset of its
    # `{`. `range` holds the byte offsets its braces span.
    @enforce_keys [:entries, :range, :span]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            entries: [Soundcheck.JS.Extractor.Facts.entry()],
            range: {non_neg_integer(), non_neg_integer()},
            span: Soundcheck.Span.t()
          }
  end

  defmodule LiveSocket do
    @moduledoc false
    # A `new LiveSocket(...)` call. `hooks` refers to its `hooks` option,
    # `nil` when the call passes none.
    @enforce_keys [:hooks, :span]
    defstruct @enforce_keys

    @type t :: %__MODULE__{hooks: Soundcheck.JS.Extractor.ref() | nil, span: Soundcheck.Span.t()}
  end

  defmodule WindowListener do
    @moduledoc false
    # A `window.addEventListener("phx:event", ...)` call. `event` is the
    # name without the `phx:` prefix.
    @enforce_keys [:event, :span]
    defstruct @enforce_keys

    @type t :: %__MODULE__{event: String.t(), span: Soundcheck.Span.t()}
  end

  defmodule HookEvents do
    @moduledoc false
    @enforce_keys [:pushes, :handles]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            pushes: [Soundcheck.JS.Extractor.Push.t()],
            handles: [Soundcheck.JS.Extractor.Handle.t()]
          }
  end

  @type push :: Push.t()
  @type handle :: Handle.t()
  @type hook_events :: HookEvents.t()

  defmodule Facts do
    @moduledoc false
    @enforce_keys [:file]
    defstruct [
      :file,
      objects: %{},
      bindings: %{},
      member_assigns: [],
      object_assigns: [],
      imports: %{},
      exports: %{},
      export_spans: %{},
      exports_open: false,
      live_sockets: [],
      pushes: [],
      handles: [],
      window_listeners: []
    ]

    @type ref :: Soundcheck.JS.Extractor.ref()

    @typedoc "One entry of an object literal. `:computed` covers every form the extractor cannot name."
    @type entry ::
            {:key, String.t(), ref()} | {:spread, ref()} | {:method, String.t()} | :computed

    @type object :: Soundcheck.JS.Extractor.Object.t()

    @type t :: %__MODULE__{
            file: Path.t(),
            objects: %{non_neg_integer() => object()},
            bindings: %{String.t() => ref()},
            member_assigns: [{target :: String.t(), key :: String.t(), ref()}],
            object_assigns: [{target :: String.t(), [ref()]}],
            imports: %{String.t() => {source :: String.t(), String.t() | :default | :namespace}},
            exports: %{(String.t() | :default) => ref()},
            export_spans: %{String.t() => Soundcheck.Span.t()},
            exports_open: boolean(),
            live_sockets: [Soundcheck.JS.Extractor.LiveSocket.t()],
            pushes: [Soundcheck.JS.Extractor.Push.t()],
            handles: [Soundcheck.JS.Extractor.Handle.t()],
            window_listeners: [Soundcheck.JS.Extractor.WindowListener.t()]
          }
  end

  # Token patterns: an identifier or punctuator with the given text.
  defmacrop id(name), do: quote(do: {:ident, unquote(name), _, _})
  defmacrop p(op), do: quote(do: {:punct, unquote(op), _, _})

  defguardp is_dot(token)
            when is_tuple(token) and elem(token, 0) == :punct and elem(token, 1) == "."

  @declarators ["const", "let", "var"]
  @hook_calls ["pushEvent", "pushEventTo", "handleEvent"]
  @import_clause_limit 65

  # The recognizers prepend these facts; `extract/2` restores source order.
  @prepended ~w(member_assigns object_assigns live_sockets pushes handles window_listeners)a

  @doc """
  Extracts facts from `source`.

  Options:

    * `:file` - the file path recorded in spans (default `"nofile"`)
    * `:position` - a function from byte offset to file `{line, column}`,
      for script bodies embedded in another file (default: positions
      within `source`)
  """
  @spec extract(String.t(), keyword()) :: Facts.t()
  def extract(source, opts \\ []) do
    file = Keyword.get(opts, :file, "nofile")
    index = LineIndex.new(source)
    tokens = Lexer.tokenize(source)
    quads = Enum.chunk_every(tokens, 4, 1, :discard)

    ctx = %{
      file: file,
      position: Keyword.get(opts, :position, &LineIndex.position(index, &1)),
      # Names bound to `this` (`const self = this`) and fields assigned on
      # it (`this.hook = hook`) anywhere in the file.
      this_aliases:
        for([id(kw), id(name), p("="), id("this")] <- quads, kw in @declarators, do: name),
      this_fields:
        for([id("this"), p("."), id(field), p("=")] <- quads, into: MapSet.new(), do: field)
    }

    facts = scan([nil | tokens], %Facts{file: file}, ctx)
    Enum.reduce(@prepended, facts, &Map.update!(&2, &1, fn list -> Enum.reverse(list) end))
  end

  @doc "Returns the pushes and handled events lexically inside the object `id`."
  @spec events_in(Facts.t(), non_neg_integer()) :: hook_events()
  def events_in(%Facts{objects: objects} = facts, id) do
    %Object{range: {from, to}} = Map.fetch!(objects, id)
    inside? = &(&1.offset >= from and &1.offset < to)

    %HookEvents{
      pushes: Enum.filter(facts.pushes, inside?),
      handles: Enum.filter(facts.handles, inside?)
    }
  end

  # Try each token as a starting point so nested forms count too, such as a
  # binding inside a hook method. The window's head is the previous token.
  defp scan([_prev], facts, _ctx), do: facts

  defp scan([_prev | rest] = window, facts, ctx),
    do: scan(rest, recognize(window, facts, ctx) || facts, ctx)

  defp recognize([_, id(kw), id(name), p("=") | value], facts, ctx) when kw in @declarators,
    do: register_objects(put_in(facts.bindings[name], value_ref(value)), value, ctx)

  # A member assignment, unless it assigns a nested member (`a.b.c = ...`).
  defp recognize([prev, id(target), p("."), id(key), p("=") | value], facts, ctx)
       when not is_dot(prev), do: member_assign(facts, ctx, target, key, value)

  defp recognize(
         [prev, id(target), p("["), {:string, key, _, _}, p("]"), p("=") | value],
         facts,
         ctx
       )
       when not is_dot(prev), do: member_assign(facts, ctx, target, key, value)

  defp recognize([_, id("Object"), p("."), id("assign") | [p("(") | _] = call], facts, ctx) do
    case Lexer.arguments(call) do
      {[[id(target)] | sources], _last} ->
        facts = prepend(facts, :object_assigns, {target, Enum.map(sources, &value_ref/1)})
        Enum.reduce(sources, facts, &register_objects(&2, &1, ctx))

      _other ->
        facts
    end
  end

  defp recognize([_, id("import") | rest], facts, _ctx), do: import_decl(facts, rest)

  defp recognize([_, id("export"), id("default") | value], facts, ctx),
    do: register_objects(put_in(facts.exports[:default], value_ref(value)), value, ctx)

  defp recognize([_, id("export") | rest], facts, ctx) do
    facts = export_decl(facts, rest)
    %{facts | export_spans: Enum.into(export_spans(rest, ctx), facts.export_spans)}
  end

  defp recognize([_, id("new") | [id(_) | _] = rest], facts, ctx) do
    with {:ok, call, start} <- live_socket_constructor(rest),
         do: live_socket(facts, ctx, call, start)
  end

  defp recognize([_, id("window"), p("."), id("addEventListener"), p("(") | args], facts, ctx),
    do: window_listener(facts, ctx, args)

  # `this.pushEvent(...)`, or `this.field.pushEvent(...)` for a field the
  # file assigns on `this`.
  defp recognize([_, id(receiver), p(".") | rest], facts, ctx) do
    case rest do
      [{:ident, name, start, _} | [p("(") | _] = call] when name in @hook_calls ->
        if this?(ctx, receiver), do: hook_call(facts, ctx, name, call, start)

      [id(field), p("."), {:ident, name, start, _} | [p("(") | _] = call]
      when name in @hook_calls ->
        if this?(ctx, receiver) and field in ctx.this_fields,
          do: hook_call(facts, ctx, name, call, start)

      _other ->
        nil
    end
  end

  defp recognize(_window, _facts, _ctx), do: nil

  # Accept qualified constructors such as `new A.B.LiveSocket(...)`. Anchor
  # the call at `LiveSocket`.
  defp live_socket_constructor([{:ident, "LiveSocket", start, _} | [p("(") | _] = call]),
    do: {:ok, call, start}

  defp live_socket_constructor([id(_), p(".") | rest]), do: live_socket_constructor(rest)
  defp live_socket_constructor(_tokens), do: nil

  defp window_listener(facts, ctx, [{kind, "phx:" <> event, start, stop} | _])
       when kind in [:string, :template],
       do:
         prepend(facts, :window_listeners, %WindowListener{
           event: event,
           span: span(ctx, start, stop)
         })

  defp window_listener(_facts, _ctx, _args), do: nil

  defp member_assign(facts, ctx, target, key, value),
    do:
      register_objects(
        prepend(facts, :member_assigns, {target, key, value_ref(value)}),
        value,
        ctx
      )

  defp live_socket(facts, ctx, call, start) do
    {args, last} = Lexer.arguments(call)
    span = span(ctx, start, token_stop(last))

    case args do
      [_url, _socket, opts | _] ->
        socket = %LiveSocket{hooks: hooks_option(opts), span: span}
        facts |> prepend(:live_sockets, socket) |> register_objects(opts, ctx)

      _fewer ->
        prepend(facts, :live_sockets, %LiveSocket{hooks: nil, span: span})
    end
  end

  # The `hooks` value inside the options object literal, or
  # `{:options, ref}` when the options are a variable the registry resolves.
  defp hooks_option([p("{") | _] = opts),
    do: hooks_entry(for {entry, _value} <- entries(elem(Lexer.arguments(opts), 0)), do: entry)

  defp hooks_option(opts), do: {:options, value_ref(opts)}

  @doc "Returns the hooks reference from the entries of a LiveSocket options object."
  @spec hooks_entry([Facts.entry()]) :: ref() | nil
  def hooks_entry(entries) do
    Enum.find_value(entries, fn
      {:key, "hooks", ref} -> ref
      _entry -> nil
    end)
  end

  defp hook_call(facts, ctx, name, call, start) do
    {args, last} = Lexer.arguments(call)
    {first, second} = first_two(args)
    span = span(ctx, start, token_stop(last))

    case name do
      "handleEvent" ->
        prepend(facts, :handles, %Handle{event: event_arg(first), offset: start, span: span})

      "pushEvent" ->
        push = %Push{
          kind: :push_event,
          event: event_arg(first),
          target: :view,
          offset: start,
          span: span
        }

        prepend(facts, :pushes, push)

      "pushEventTo" ->
        push = %Push{
          kind: :push_event_to,
          event: event_arg(second),
          target: target_arg(ctx, first),
          offset: start,
          span: span
        }

        prepend(facts, :pushes, push)
    end
  end

  defp first_two([first, second | _rest]), do: {first, second}
  defp first_two([first]), do: {first, nil}
  defp first_two([]), do: {nil, nil}

  defp event_arg([{kind, value, _, _}]) when kind in [:string, :template] and is_binary(value),
    do: {:literal, value}

  defp event_arg(_arg), do: :dynamic

  defp target_arg(_ctx, [{:string, selector, _, _}]), do: {:selector, selector}

  defp target_arg(ctx, [id(receiver), p("."), id("el")]),
    do: if(this?(ctx, receiver), do: :self_el, else: :dynamic)

  defp target_arg(_ctx, _arg), do: :dynamic

  # import X from "s" | import {a, b as c} from "s" | import X, {a} from "s"
  # | import * as X from "s"
  defp import_decl(facts, tokens) do
    case import_clause_and_source(tokens, @import_clause_limit, []) do
      {:ok, clause, source} ->
        imports =
          for {local, imported} <- import_clause(clause, []), do: {local, {source, imported}}

        %{facts | imports: Enum.into(imports, facts.imports)}

      :error ->
        facts
    end
  end

  # Stop at a semicolon or the token limit so `import(...)` cannot borrow
  # `from` from a later statement beyond that boundary.
  defp import_clause_and_source([id("from"), {:string, source, _, _} | _], _limit, clause),
    do: {:ok, Enum.reverse(clause), source}

  defp import_clause_and_source([p(";"), _next | _], _limit, _clause), do: :error

  defp import_clause_and_source([token, next | rest], limit, clause) when limit > 1,
    do: import_clause_and_source([next | rest], limit - 1, [token | clause])

  defp import_clause_and_source(_tokens, _limit, _clause), do: :error

  defp import_clause([], acc), do: acc

  defp import_clause([p("*"), id("as"), id(local) | rest], acc),
    do: import_clause(rest, [{local, :namespace} | acc])

  defp import_clause([p("{") | rest], acc), do: named_imports(rest, acc)
  defp import_clause([id("type") | rest], acc), do: import_clause(rest, acc)
  defp import_clause([id(local) | rest], acc), do: import_clause(rest, [{local, :default} | acc])
  defp import_clause([_token | rest], acc), do: import_clause(rest, acc)

  defp named_imports([p("}") | rest], acc), do: import_clause(rest, acc)

  defp named_imports([id(name), id("as"), id(local) | rest], acc),
    do: named_imports(rest, [{local, name} | acc])

  defp named_imports([id(name) | rest], acc), do: named_imports(rest, [{name, name} | acc])
  defp named_imports([_token | rest], acc), do: named_imports(rest, acc)
  defp named_imports([], acc), do: acc

  # Functions and classes expose a name but no object we can follow. Star
  # and destructuring exports can hide names, so leave the export set open.
  defp export_decl(facts, [id(kw), id(name), p("=") | _]) when kw in @declarators,
    do: put_in(facts.exports[name], {:ident, name})

  defp export_decl(facts, [p("{") | _] = tokens) do
    case Lexer.enclosed(tokens) do
      {:ok, inner, _close, _rest} ->
        exports = for {local, name} <- named_imports(inner, []), do: {local, {:ident, name}}
        %{facts | exports: Enum.into(exports, facts.exports)}

      :error ->
        facts
    end
  end

  defp export_decl(facts, [id(kw), id(name) | _]) when kw in ["function", "class"],
    do: put_in(facts.exports[name], :other)

  defp export_decl(facts, [id("async"), id("function"), id(name) | _]),
    do: put_in(facts.exports[name], :other)

  defp export_decl(facts, [p("*") | _]), do: %{facts | exports_open: true}

  defp export_decl(facts, [id(kw), p(bracket) | _])
       when kw in @declarators and bracket in ["{", "["], do: %{facts | exports_open: true}

  defp export_decl(facts, _tokens), do: facts

  # Where the file names each export. `export {a as b}` also maps `a`, which
  # no export lookup asks for.
  defp export_spans([p("{") | _] = tokens, ctx) do
    case Lexer.enclosed(tokens) do
      {:ok, inner, _close, _rest} ->
        for {:ident, name, start, stop} <- inner, do: {name, span(ctx, start, stop)}

      :error ->
        []
    end
  end

  defp export_spans([id("async") | rest], ctx), do: export_spans(rest, ctx)

  defp export_spans([id(kw), {:ident, name, start, stop} | _], ctx)
       when kw in ["function", "class" | @declarators], do: [{name, span(ctx, start, stop)}]

  defp export_spans(_tokens, _ctx), do: []

  # The ref for the value that starts `tokens`: an object literal, or an
  # identifier that is the whole value.
  defp value_ref([{:punct, "{", start, _} | _]), do: {:object, start}
  defp value_ref([id(name)]), do: {:ident, name}

  defp value_ref([id(name), {:punct, p, _, _} | _]) when p in [",", ";", ")", "}", "]"],
    do: {:ident, name}

  defp value_ref([id(name), {type, _, _, _} | _]) when type != :punct, do: {:ident, name}
  defp value_ref(_tokens), do: :other

  # Index nested object literals too. An unmatched opening brace spans only
  # itself and contributes no entries.
  defp register_objects(facts, [{:punct, "{", start, _} | _] = tokens, ctx) do
    {items, close} = Lexer.arguments(tokens)
    {entries, stop} = {entries(items), token_stop(close)}

    object = %Object{
      entries: Enum.map(entries, &elem(&1, 0)),
      range: {start, stop},
      span: span(ctx, start, stop)
    }

    Enum.reduce(
      entries,
      put_in(facts.objects[start], object),
      &register_objects(&2, elem(&1, 1), ctx)
    )
  end

  defp register_objects(facts, _tokens, _ctx), do: facts

  # Each entry with its value tokens. An empty item has no value we can
  # follow.
  defp entries(items), do: for([_ | _] = item <- items, do: entry(item))

  defp entry([p("...") | value]), do: {{:spread, value_ref(value)}, value}
  defp entry([p("[") | _]), do: {:computed, []}

  defp entry([{kind, name, _, _}, p(":") | value]) when kind in [:ident, :string],
    do: {{:key, name, value_ref(value)}, value}

  defp entry([id(name)]), do: {{:key, name, {:ident, name}}, []}

  defp entry([id(modifier), id(name), p("(") | _]) when modifier in ["async", "get", "set"],
    do: {{:method, name}, []}

  defp entry([id(name), p("(") | _]), do: {{:method, name}, []}
  defp entry(_tokens), do: {:computed, []}

  defp prepend(facts, key, item), do: Map.update!(facts, key, &[item | &1])

  defp this?(ctx, receiver), do: receiver == "this" or receiver in ctx.this_aliases

  defp token_stop({_type, _value, _start, stop}), do: stop

  defp span(ctx, start, stop), do: Span.new(ctx.file, ctx.position.(start), ctx.position.(stop))
end
