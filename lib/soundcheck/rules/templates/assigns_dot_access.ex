defmodule Soundcheck.Rules.Templates.AssignsDotAccess do
  use Soundcheck.Rule,
    id: "SC0302",
    name: "AssignsDotAccess",
    base_priority: :low,
    category: :readability,
    confidence: :high,
    tier: :syntactic,
    default: false,
    summary: "`assigns.key` where `@key` is idiomatic",
    explanations: [
      check: """
      Flags `assigns.key` in template expressions where `@key` is the
      idiomatic spelling. LiveView tracks both the same way, so this is a
      consistency rule, not a performance one.

      Before:

          <p>{assigns.title}</p>

      After:

          <p>{@title}</p>

      `assigns[:key]` is not reported: it returns `nil` for a missing key
      where `@key` raises, so the two are not interchangeable.
      """
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Reads
  alias Soundcheck.Span

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, _params) do
    for template <- graph.templates,
        expression <- Reads.expressions(template),
        {key, meta} <- dot_accesses(expression) do
      written = "assigns.#{key}"
      span = Span.covering(template.file, meta, written)

      Diagnostic.new(__MODULE__, span, "Write `@#{key}` instead of `#{written}`.",
        anchor: Anchors.for_template(graph, template, span)
      )
    end
  end

  defp dot_accesses(ast) do
    for {{:., _, [{:assigns, meta, context}, key]}, _, []} <- Macro.prewalker(ast),
        is_atom(context) and is_atom(key),
        do: {key, meta}
  end
end
