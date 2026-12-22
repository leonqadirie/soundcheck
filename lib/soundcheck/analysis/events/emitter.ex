defmodule Soundcheck.Analysis.Events.Emitter do
  @moduledoc false

  alias Soundcheck.Graph
  alias Soundcheck.Heex.KeywordAttrs
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Reads
  alias Soundcheck.Heex.Template
  alias Soundcheck.Heex.Walker
  alias Soundcheck.Span

  @event_attrs ~w(phx-click phx-click-away phx-submit phx-change phx-blur phx-focus
                  phx-keydown phx-keyup phx-window-blur phx-window-focus
                  phx-window-keydown phx-window-keyup phx-viewport-top phx-viewport-bottom)

  # LiveView runs these as JS commands, so only a `JS.push` in them sends an
  # event. `phx-disconnected` is absent: a push fails without a connection.
  @lifecycle_attrs ~w(phx-mounted phx-connected phx-remove)

  # Tags that render a `<form>` with the attributes they are given.
  @form_tags ~w(form .form .simple_form Phoenix.Component.form)

  @type target :: :none | explicit_target()
  @type explicit_target() ::
          :myself | {:assign, atom()} | :self_el | {:selector, String.t()} | :dynamic

  # One event emitter: an event attribute or a `JS.push` call. `value` is
  # the AST of a push's `:value` option, `:dynamic` when the options are not
  # written in place, or `nil`.
  @enforce_keys [:event, :target, :via, :span]
  defstruct [:event, :target, :via, :span, :value]

  @type t :: %__MODULE__{
          event: {:literal, String.t()} | {:forward, atom()} | :dynamic,
          target: target() | nil,
          via: String.t(),
          span: Span.t(),
          value: Macro.t() | nil
        }

  @doc """
  Returns the event emitters in `template`: its elements' in source order,
  then those of keyword attributes (`link(..., phx_click: "x")`, see
  `Soundcheck.Heex.KeywordAttrs`). Events named `lv:...` are LiveView's
  own (`lv:clear-flash`) and never appear.
  """
  @spec from_template(Template.t(), MapSet.t({atom(), arity()})) :: [t()]
  def from_template(%Template{root: root}, js_helpers \\ MapSet.new()) do
    (Walker.elements(root) ++ KeywordAttrs.elements(root))
    |> Enum.flat_map(&from_element(&1, js_helpers))
    |> Enum.reject(&match?(%__MODULE__{event: {:literal, "lv:" <> _}}, &1))
  end

  @doc """
  Returns the strings in `template`'s expressions that may name an event no
  emitter from `from_template/2` accounts for, such as the `JS.push` of
  `<.modal on_cancel={JS.push("close")}>`. Returns `:dynamic` when some push
  computes its event name. The strings prove a possible use, not a receiver.
  """
  @spec possible_events(Template.t(), MapSet.t({atom(), arity()})) :: [String.t()] | :dynamic
  def possible_events(%Template{root: root, file: file} = template, js_helpers) do
    expressions = Reads.expressions(template)

    if Enum.any?(expressions, fn ast ->
         Enum.any?(js_pushes(ast, file), &(&1.event == :dynamic))
       end) do
      :dynamic
    else
      strings =
        for ast <- expressions, text when is_binary(text) <- Macro.prewalker(ast), do: text

      routed =
        for %__MODULE__{via: "JS.push", event: {:literal, event}} <-
              from_template(template, js_helpers),
            do: event

      recovery =
        for %Node.Element{attrs: attrs} <- Walker.elements(root),
            %Node.Attr{name: "phx-auto-recover", value: {:string, event, _, _}} <- attrs,
            do: event

      (strings -- routed) ++ recovery
    end
  end

  @doc """
  Returns the `{name, arity}` of every project function that builds `JS`
  commands without `JS.push`, such as a `toggle/2` helper around
  `JS.toggle/2`. A template expression calling one emits no server event.
  Arities include those that default arguments allow.
  """
  @spec js_helpers(Graph.t()) :: MapSet.t({atom(), arity()})
  def js_helpers(%Graph{modules: modules}) do
    for entry <- modules,
        {{name, arity}, clauses} <- entry.functions,
        Enum.all?(clauses, &push_free_js?(&1.body)),
        callable <- callable_arities(clauses, arity),
        into: MapSet.new(),
        do: {name, callable}
  end

  defp push_free_js?(body),
    do: js_command?(body, MapSet.new()) and js_pushes(body, "nofile") == []

  defp callable_arities([%{args: args} | _], arity) do
    defaults = Enum.count(args, &match?({:\\, _, [_, _]}, &1))
    (arity - defaults)..arity
  end

  @doc """
  Returns the event emitters of one element, in attribute order, given
  the push-free JS helpers from `js_helpers/1`.
  """
  @spec from_element(Node.Element.t(), MapSet.t({atom(), arity()})) :: [t()]
  def from_element(%Node.Element{attrs: attrs} = element, js_helpers) do
    target = attrs |> Enum.find(&(&1.name == "phx-target")) |> element_target()

    for attr <- attrs,
        emitter <- attr_emitters(attr, target, js_helpers),
        emits?(element, attr.name, emitter),
        do: emitter
  end

  defp emits?(_element, name, _emitter) when name in @event_attrs, do: true

  # A component may render its attributes on an element with a target.
  defp emits?(%Node.Element{kind: kind}, name, emitter) when name in @lifecycle_attrs,
    do: kind == :html and emitter.via == "JS.push"

  # LiveView recovers only forms with an `id` and `phx-change`.
  defp emits?(%Node.Element{tag: tag, attrs: attrs}, "phx-auto-recover", emitter) do
    names = Enum.map(attrs, & &1.name)

    tag in @form_tags and "id" in names and "phx-change" in names and
      emitter.event != {:literal, "ignore"}
  end

  defp emits?(_element, _name, _emitter), do: false

  defp attr_emitters(
         %Node.Attr{name: name, value: {:string, event, _delimiter, span}},
         target,
         _helpers
       ), do: [%__MODULE__{event: {:literal, event}, target: target, via: name, span: span}]

  defp attr_emitters(
         %Node.Attr{name: name, value: {:expr, {:error, _reason}, _source, span}},
         target,
         _helpers
       ), do: [%__MODULE__{event: :dynamic, target: target, via: name, span: span}]

  # A `JS` command chain emits server events only through `JS.push`; a chain
  # without one (`JS.toggle(...)`) emits none. Any other expression is a
  # dynamic event name.
  defp attr_emitters(%Node.Attr{name: name, value: {:expr, ast, _source, span}}, target, helpers) do
    case {js_pushes(ast, span.file), js_command?(ast, helpers)} do
      {[], true} ->
        []

      {[], false} ->
        [%__MODULE__{event: expr_event(ast), target: target, via: name, span: span}]

      {pushes, _js?} ->
        Enum.map(pushes, &Map.update!(&1, :target, fn push_target -> push_target || target end))
    end
  end

  defp attr_emitters(%Node.Attr{}, _target, _helpers), do: []

  @doc "Reads an event expression: a literal string, or a forwarded attr such as `@event`."
  @spec expr_event(Macro.t()) :: {:literal, String.t()} | {:forward, atom()} | :dynamic
  def expr_event(event) when is_binary(event), do: {:literal, event}

  def expr_event({:@, _, [{key, _, context}]}) when is_atom(key) and is_atom(context),
    do: {:forward, key}

  def expr_event(_ast), do: :dynamic

  defp element_target(nil), do: :none

  defp element_target(%Node.Attr{value: {:string, selector, _delimiter, _span}}),
    do: {:selector, selector}

  defp element_target(%Node.Attr{value: {:expr, ast, _source, _span}}), do: expr_target(ast)
  defp element_target(%Node.Attr{}), do: :dynamic

  @doc "Reads a `phx-target` expression or the target option of a JS push."
  @spec expr_target(Macro.t()) :: :dynamic | :myself | {:assign, atom()} | {:selector, String.t()}
  def expr_target({:@, _, [{:myself, _, context}]}) when is_atom(context), do: :myself

  def expr_target({:@, _, [{key, _, context}]}) when is_atom(key) and is_atom(context),
    do: {:assign, key}

  def expr_target(selector) when is_binary(selector), do: {:selector, selector}
  def expr_target(_ast), do: :dynamic

  @doc "Extracts `JS.push` calls from a command chain, including piped commands."
  @spec js_pushes(Macro.t(), Path.t()) :: [t()]
  def js_pushes(ast, file) do
    for {{:., _, [{:__aliases__, meta, alias}, :push]}, _meta, args} <- Macro.prewalker(ast),
        alias in [[:JS], [:Phoenix, :LiveView, :JS]],
        do: push(args, meta, Enum.join(alias ++ [:push], "."), file)
  end

  defp js_command?(ast, helpers) do
    ast
    |> Macro.prewalker()
    |> Enum.any?(fn
      {{:., _, [{:__aliases__, _, alias}, _command]}, _meta, _args}
      when alias in [[:JS], [:Phoenix, :LiveView, :JS]] ->
        true

      {name, _meta, args} when is_atom(name) and is_list(args) ->
        MapSet.member?(helpers, {name, length(args)})

      _node ->
        false
    end)
  end

  defp push(args, meta, call, file) do
    {event, opts} =
      case args do
        [event | rest] when is_binary(event) -> {{:literal, event}, List.first(rest)}
        [_js, event | rest] when is_binary(event) -> {{:literal, event}, List.first(rest)}
        _dynamic -> {:dynamic, nil}
      end

    span = Span.covering(file, meta, call)

    %__MODULE__{
      event: event,
      target: push_target(opts),
      via: "JS.push",
      span: span,
      value: push_value(opts)
    }
  end

  defp push_target(nil), do: nil

  defp push_target(opts) do
    case push_option(opts, :target) do
      {:ok, target} -> expr_target(target)
      :error -> nil
    end
  end

  defp push_value(nil), do: nil

  defp push_value(opts) do
    case push_option(opts, :value) do
      {:ok, value} -> value
      :error -> nil
    end
  end

  # `JS.push("save", @opts)` and `[{:loading, "x"} | @opts]` may set any option.
  defp push_option(opts, key),
    do: if(Keyword.keyword?(opts), do: Keyword.fetch(opts, key), else: {:ok, :dynamic})
end
