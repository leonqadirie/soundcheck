defmodule Soundcheck.Heex.Walker do
  @moduledoc false

  alias Soundcheck.Heex.Node

  @doc "Every element in `nodes`, depth first, including EEx block clauses."
  @spec elements([Node.t()] | Node.t()) :: [Node.Element.t()]
  def elements(nodes) when is_list(nodes), do: Enum.flat_map(nodes, &elements/1)
  def elements(%Node.Element{children: children} = element), do: [element | elements(children)]

  def elements(%Node.EexBlock{clauses: clauses}),
    do: Enum.flat_map(clauses, &elements(&1.children))

  def elements(_node), do: []

  @doc """
  Every expression AST in `nodes` with its span, in source order, including
  ASTs that failed to parse. `clause_heads?: false` leaves out the patterns
  of later EEx block clauses.
  """
  @spec expressions([Node.t()] | Node.t(), boolean()) :: [{Node.expr(), Soundcheck.Span.t()}]
  def expressions(nodes, clause_heads? \\ true)

  def expressions(nodes, heads?) when is_list(nodes),
    do: Enum.flat_map(nodes, &expressions(&1, heads?))

  def expressions(%Node.Element{attrs: attrs, children: children}, heads?),
    do: List.flatten([attr_expressions(attrs), expressions(children, heads?)])

  def expressions(%Node.EexBlock{head: head, clauses: clauses}, heads?) do
    clauses =
      Enum.flat_map(clauses, fn clause ->
        head = if heads? and clause.ast, do: [{clause.ast, clause.span}], else: []
        List.flatten([head, expressions(clause.children, heads?)])
      end)

    [{head.ast, head.span} | clauses]
  end

  def expressions(%type{ast: ast, span: span}, _heads?) when type in [Node.BodyExpr, Node.Eex],
    do: [{ast, span}]

  def expressions(_text_or_comment, _heads?), do: []

  @doc "The expression attribute values in `attrs`, with their spans."
  @spec attr_expressions([Node.Attr.t()]) :: [{Node.expr(), Soundcheck.Span.t()}]
  def attr_expressions(attrs),
    do: for(%Node.Attr{value: {:expr, ast, _, span}} <- attrs, do: {ast, span})
end
