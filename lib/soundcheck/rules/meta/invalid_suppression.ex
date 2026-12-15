defmodule Soundcheck.Rules.Meta.InvalidSuppression do
  use Soundcheck.Rule,
    id: "SC001",
    name: "InvalidSuppression",
    base_priority: :low,
    category: :readability,
    confidence: :high,
    tier: :syntactic,
    default: true,
    summary:
      "`soundcheck:disable-*` comments naming no rule or an unknown one; with `strict`, comments without a reason",
    explanations: [
      check: """
      Flags `soundcheck:disable-*` comments that suppress nothing: comments
      that name no rule, and selectors that match no soundcheck rule (a
      mistyped id such as `SC1010`, or a renamed check). With `strict: true`,
      also flags suppressions without a ` -- reason`.

      Before:

          <%!-- soundcheck:disable-next-line SC1O1 --%>
          <button phx-click="legacy">Open</button>

      After:

          <%!-- soundcheck:disable-next-line SC101 -- pushed by the legacy widget --%>
          <button phx-click="legacy">Open</button>

      A selector is a rule id (`SC101`), a family wildcard (`SC1xx`), or a
      check's short name (`UnhandledEvent`). Each `x` matches exactly one
      digit, so `SC1xx` matches SC101 and `SC10xx` matches SC1001.

      Both Credo and `mix soundcheck` report invalid suppressions in Elixir
      sources, `.heex` templates, and JavaScript files.
      """,
      params: [
        strict: "Also report suppressions without a ` -- reason`."
      ]
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Analysis.Suggest
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Span
  alias Soundcheck.Suppression

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, params) do
    known = Keyword.fetch!(params, :rule_selectors)

    templates =
      Map.new(for %{origin: :file} = template <- graph.templates, do: {template.file, template})

    js = MapSet.new(graph.js, & &1.file)

    for file <- files(graph),
        directive <- Suppression.file_directives(file),
        problem <- problems(directive, known, Keyword.fetch!(params, :strict)) do
      start = {directive.line, directive.column}
      span = Span.new(file, start, {directive.line, directive.column + directive.length})

      # Credo files a finding without an anchor under its JavaScript file.
      anchor =
        cond do
          template = templates[file] -> Anchors.for_template(graph, template, span)
          MapSet.member?(js, file) -> nil
          true -> span
        end

      Diagnostic.new(__MODULE__, span, problem, anchor: anchor)
    end
  end

  defp files(graph) do
    heex = for %{origin: :file, file: file} <- graph.templates, do: file
    js = for %{file: file} <- graph.js, do: file
    Enum.uniq(Enum.map(graph.modules, & &1.file) ++ heex ++ js)
  end

  defp problems(%{selectors: []}, _known, _strict?),
    do: [
      "This suppression names no rule, so it suppresses nothing; add a rule id such as `SC101`."
    ]

  defp problems(directive, known, strict?) do
    unknown =
      for selector <- directive.selectors, not known?(selector, known) do
        hint =
          case Suggest.closest(selector, known) do
            nil -> ""
            suggestion -> " Did you mean `#{suggestion}`?"
          end

        "`#{selector}` matches no soundcheck rule, so this suppression does nothing for it.#{hint}"
      end

    missing_reason =
      if strict? and directive.reason == nil,
        do: ["This suppression gives no reason; add one after ` -- `."],
        else: []

    unknown ++ missing_reason
  end

  defp known?(selector, known) do
    selector in known or
      (Suppression.wildcard?(selector) and
         Enum.any?(known, &Suppression.wildcard_matches?(selector, &1)))
  end
end
