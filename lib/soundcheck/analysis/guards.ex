defmodule Soundcheck.Analysis.Guards do
  @moduledoc false
  # A literal attr or its default can rule out an enclosing `:if`, such as
  # `:if={@enabled}` with `enabled={false}`. Recognize bare assigns,
  # negations and conjunctions. Proving the element renders requires every
  # enclosing condition to hold.

  alias Soundcheck.Beam.Introspect
  alias Soundcheck.Graph.RenderIndex
  alias Soundcheck.Heex.Node
  alias Soundcheck.Span

  @type guard :: {atom(), :truthy | :falsy}

  @typedoc """
  One condition around a location: an `:if` that reads only guards, or
  `:opaque` for any other `:if` and for `if`, `unless`, `case`, and `cond`
  EEx blocks.
  """
  @type condition :: {:guards, [guard()]} | :opaque

  @eex_conditionals [:if, :unless, :case, :cond]

  @doc "The guards of every element in `nodes` that encloses `span`."
  @spec at([Node.t()], Span.t()) :: [guard()]
  def at(nodes, %Span{start: start}) when is_list(nodes) do
    for {:if, {:expr, ast, _source, _span}} <- enclosing(nodes, start),
        guard <- elem(guards(ast, :truthy), 0),
        do: guard
  end

  @doc "Every condition in `nodes` that encloses `span`, outermost first."
  @spec conditions([Node.t()], Span.t()) :: [condition()]
  def conditions(nodes, %Span{start: start}) when is_list(nodes),
    do: Enum.map(enclosing(nodes, start), &condition/1)

  defp condition({:if, {:expr, ast, _source, _span}}) do
    case guards(ast, :truthy) do
      {guards, true} -> {:guards, guards}
      {_partial, false} -> :opaque
    end
  end

  defp condition(_other_if_or_eex_conditional), do: :opaque

  # `{:if, value}` for each `:if` attr and `:eex` for each conditional EEx
  # block that encloses `position`, outermost first.
  defp enclosing(nodes, position), do: Enum.flat_map(nodes, &enclosing_node(&1, position))

  defp enclosing_node(%Node.Element{span: span} = element, position) do
    if Span.contains?(span, position),
      do:
        for(%Node.Attr{name: ":if", value: value} <- element.attrs, do: {:if, value}) ++
          enclosing(element.children, position),
      else: []
  end

  defp enclosing_node(%Node.EexBlock{span: span, head: head, clauses: clauses}, position) do
    if Span.contains?(span, position) do
      inner = Enum.flat_map(clauses, &enclosing(&1.children, position))

      if match?({kind, _, _} when kind in @eex_conditionals, head.ast),
        do: [:eex | inner],
        else: inner
    else
      []
    end
  end

  defp enclosing_node(_node, _position), do: []

  # The guards `ast` reads, and whether it reads nothing else.
  defp guards({:@, _, [{key, _, context}]}, want) when is_atom(key) and is_atom(context),
    do: {[{key, want}], true}

  defp guards({negation, _, [operand]}, want) when negation in [:!, :not],
    do: guards(operand, flip(want))

  defp guards({conjunction, _, [left, right]}, :truthy) when conjunction in [:&&, :and] do
    {left, left_full?} = guards(left, :truthy)
    {right, right_full?} = guards(right, :truthy)
    {left ++ right, left_full? and right_full?}
  end

  defp guards(_ast, _want), do: {[], false}

  @doc """
  Whether the call site `element` of `callee` proves every one of
  `conditions`: each reads only guards, and the call site passes, or
  defaults, a value of the wanted truthiness for each.
  """
  @spec holds?([condition()], Node.Element.t(), RenderIndex.callee()) :: boolean()
  def holds?(conditions, %Node.Element{} = element, callee) do
    Enum.all?(conditions, fn
      {:guards, guards} ->
        Enum.all?(guards, fn {key, want} ->
          value(element, key, callee) == {:known, want == :truthy}
        end)

      :opaque ->
        false
    end)
  end

  defp flip(:truthy), do: :falsy
  defp flip(:falsy), do: :truthy

  @doc """
  Whether the call site `element` of `callee` fails one of `guards`, so the
  guarded content never renders from it.
  """
  @spec excluded?([guard()], Node.Element.t(), RenderIndex.callee()) :: boolean()
  def excluded?(guards, %Node.Element{} = element, callee) do
    Enum.any?(guards, fn {key, want} ->
      case value(element, key, callee) do
        {:known, truthy?} -> truthy? != (want == :truthy)
        :unknown -> false
      end
    end)
  end

  # A spread (`{@rest}`) before the attr may set it, so it reads as unknown.
  defp value(%Node.Element{attrs: attrs}, key, callee) do
    name = Atom.to_string(key)

    case Enum.find(attrs, &(&1.name in [name, :root])) do
      %Node.Attr{name: :root} ->
        :unknown

      %Node.Attr{value: {:expr, literal, _source, _span}} when literal in [true, false, nil] ->
        {:known, truthy?(literal)}

      %Node.Attr{value: {:string, _value, _delimiter, _span}} ->
        {:known, true}

      # A bare attribute (`<.tile feature_toggle?>`) passes `true`.
      %Node.Attr{value: nil} ->
        {:known, true}

      %Node.Attr{} ->
        :unknown

      nil ->
        default(callee, key)
    end
  end

  defp default({:function, module, fun}, key) do
    with {:ok, %{^fun => %{attrs: attrs}}} <- Introspect.components(module),
         %{opts: opts} <- Enum.find(attrs, &(&1.name == key)),
         {:ok, default} <- Keyword.fetch(opts, :default),
         true <- literal?(default) do
      {:known, truthy?(default)}
    else
      _unknown -> :unknown
    end
  end

  defp default(_callee, _key), do: :unknown

  defp literal?(value), do: is_atom(value) or is_binary(value) or is_number(value)

  defp truthy?(value), do: value not in [false, nil]
end
