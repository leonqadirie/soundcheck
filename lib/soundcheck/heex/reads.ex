defmodule Soundcheck.Heex.Reads do
  @moduledoc false
  # Skip expressions that failed to parse, but include reads in EEx clause
  # heads as well as the body.

  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Template
  alias Soundcheck.Heex.Walker
  alias Soundcheck.Span

  defmodule Read do
    @moduledoc false
    # One `@key` read. The span covers `@` and the key.
    @enforce_keys [:key, :span]
    defstruct [:key, :span]

    @type t :: %__MODULE__{key: atom(), span: Span.t()}
  end

  @type read :: Read.t()

  @spec assigns(Template.t()) :: [read()]
  def assigns(%Template{file: file} = template),
    do: template |> expressions() |> Enum.flat_map(&reads_in(&1, file))

  @doc "Every parsed expression AST in the template, in source order."
  @spec expressions(Template.t()) :: [Macro.t()]
  def expressions(%Template{root: root}), do: node_expressions(root)

  @doc "Every parsed expression AST in `nodes` and their descendants, in source order."
  @spec node_expressions([Node.t()]) :: [Macro.t()]
  def node_expressions(nodes),
    do: for({ast, _span} <- Walker.expressions(nodes), not match?({:error, _}, ast), do: ast)

  @doc """
  The `@assign` reads that run on every render: reads inside an element
  with `:if` (other than the condition itself) or `:for` (other than its
  generator), inside an EEx block's clauses, or inside a slot are left out,
  because they run only on some renders. With both `:for` and `:if`, the
  condition runs for each item. Within an expression, the branches of `if`
  and its like, the right side of `&&` and `||`, and closures are left out
  too.
  """
  @spec unconditional(Template.t()) :: [read()]
  def unconditional(%Template{root: root, file: file}) do
    root
    |> unconditional_expressions([])
    |> Enum.reverse()
    |> Enum.map(&always_evaluated/1)
    |> Enum.flat_map(&reads_in(&1, file))
  end

  # These evaluate their first argument, then the rest only sometimes.
  @conditional [:if, :unless, :case, :with, :for, :&&, :||, :and, :or]

  defp always_evaluated(ast), do: Macro.prewalk(ast, &drop_conditional/1)

  # A pipe evaluates like the call it makes: `@a |> case do ... end` reads
  # `@a` first, then one of the branches.
  defp drop_conditional({:|>, _, [left, {form, meta, args}]}) when is_list(args),
    do: drop_conditional({form, meta, [left | args]})

  # Operators can be piped into only as `Kernel.&&(...)`.
  defp drop_conditional({{:., _, [{:__aliases__, _, [:Kernel]}, form]}, meta, args})
       when form in @conditional, do: drop_conditional({form, meta, args})

  defp drop_conditional({form, meta, [first | _]}) when form in @conditional,
    do: {:__block__, meta, [first]}

  defp drop_conditional({form, _, _}) when form in [:fn, :&, :cond], do: nil
  defp drop_conditional(node), do: node

  defp unconditional_expressions(nodes, acc) when is_list(nodes),
    do: Enum.reduce(nodes, acc, &unconditional_expressions/2)

  defp unconditional_expressions(%Node.Element{kind: :slot}, acc), do: acc

  defp unconditional_expressions(%Node.Element{attrs: attrs, children: children}, acc) do
    loop = Enum.find(attrs, &(&1.name == ":for"))

    case loop || Enum.find(attrs, &(&1.name == ":if")) do
      %Node.Attr{value: {:expr, generator_or_condition, _source, _span}} ->
        [generator_or_condition | acc]

      _unconditional ->
        exprs = for {ast, _span} <- Walker.attr_expressions(attrs), do: ast
        unconditional_expressions(children, Enum.reverse(exprs, acc))
    end
  end

  defp unconditional_expressions(%Node.BodyExpr{ast: ast}, acc), do: [ast | acc]
  defp unconditional_expressions(%Node.Eex{ast: ast}, acc), do: [ast | acc]
  defp unconditional_expressions(%Node.EexBlock{head: head}, acc), do: [head.ast | acc]
  defp unconditional_expressions(_text_or_comment, acc), do: acc

  defp reads_in({:error, _reason}, _file), do: []

  defp reads_in(ast, file) do
    for {:@, meta, [{key, _, context}]} <- Macro.prewalker(ast),
        is_atom(key) and is_atom(context),
        do: read(key, meta, file)
  end

  defp read(key, meta, file) do
    %Read{key: key, span: Span.covering(file, meta, "@#{key}")}
  end
end
