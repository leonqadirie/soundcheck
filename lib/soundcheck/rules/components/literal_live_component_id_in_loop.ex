defmodule Soundcheck.Rules.Components.LiteralLiveComponentIdInLoop do
  use Soundcheck.Rule,
    id: "SC1203",
    name: "LiteralLiveComponentIdInLoop",
    base_priority: :high,
    category: :warning,
    confidence: :high,
    tier: :syntactic,
    default: true,
    summary:
      "`<.live_component>` with a literal `module` and `id` inside a loop, which raises once the loop renders two items",
    explanations: [
      check: """
      Flags `<.live_component>` calls with a literal module and id inside
      a loop: on an element with `:for`, or under one or a `<%= for ... %>`
      block. LiveView identifies a component by its module and id, so it
      raises "found duplicate ID" as soon as the loop renders two items.

      Before:

          <.live_component :for={post <- @posts} module={PostComponent} id="post" post={post} />

      After:

          <.live_component :for={post <- @posts} module={PostComponent} id={"post-\#{post.id}"} post={post} />

      The check requires a literal module such as `module={PostComponent}`.
      It skips `module={widget.module}` because different modules can share
      an id.

      An id counts as literal when it is a plain string or an expression
      without variables or assigns, such as `id={"post"}` or `id={:new}`.
      """
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Node
  alias Soundcheck.Rules.Helpers

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, _params) do
    for template <- graph.templates,
        {id, span} <- looped_ids(template.root, false) do
      Diagnostic.new(
        __MODULE__,
        span,
        "This `<.live_component>` repeats the literal id #{inspect(id)} on every loop " <>
          "iteration, so LiveView raises once the loop renders two items.",
        suggestion: "Derive the id from the loop item, such as `id={\"post-\#{post.id}\"}`.",
        anchor: Anchors.for_template(graph, template, span)
      )
    end
  end

  defp looped_ids(nodes, in_loop?) when is_list(nodes),
    do: Enum.flat_map(nodes, &looped_ids(&1, in_loop?))

  defp looped_ids(%Node.Element{children: children} = element, in_loop?) do
    in_loop? = in_loop? or Helpers.attr?(element, ":for")
    own = if in_loop?, do: literal_id(element), else: []
    List.flatten([own, looped_ids(children, in_loop?)])
  end

  defp looped_ids(%Node.EexBlock{head: %{ast: ast}, clauses: clauses}, in_loop?) do
    in_loop? = in_loop? or match?({:for, _, _}, ast)
    Enum.flat_map(clauses, &looped_ids(&1.children, in_loop?))
  end

  defp looped_ids(_node, _in_loop?), do: []

  # LiveView keys components by module and id, so iterations that may
  # render different modules can share an id.
  defp literal_id(%Node.Element{tag: ".live_component", attrs: attrs} = element) do
    if literal_module?(element), do: Enum.flat_map(attrs, &id_attr/1), else: []
  end

  defp literal_id(_element), do: []

  defp literal_module?(element) do
    case Helpers.attr_value(element, "module") do
      {:expr, {:__aliases__, _, parts}, _source, _span} -> Enum.all?(parts, &is_atom/1)
      {:expr, module, _source, _span} -> is_atom(module) and module not in [nil, true, false]
      _other -> false
    end
  end

  defp id_attr(%Node.Attr{name: "id", value: {:string, id, _delimiter, span}}), do: [{id, span}]

  defp id_attr(%Node.Attr{name: "id", value: {:expr, ast, _source, span}}),
    do: if(constant?(ast), do: [{ast, span}], else: [])

  defp id_attr(_attr), do: []

  # An expression without variables, assigns, or calls evaluates to the
  # same value on every iteration.
  defp constant?({:error, _reason}), do: false
  defp constant?(ast), do: Macro.quoted_literal?(ast)
end
