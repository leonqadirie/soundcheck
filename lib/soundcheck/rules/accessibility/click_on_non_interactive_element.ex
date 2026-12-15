defmodule Soundcheck.Rules.Accessibility.ClickOnNonInteractiveElement do
  use Soundcheck.Rule,
    id: "SC0901",
    name: "ClickOnNonInteractiveElement",
    base_priority: :normal,
    category: :design,
    confidence: :high,
    tier: :syntactic,
    default: false,
    summary: "`phx-click` on non-interactive elements without role or keyboard support",
    param_defaults: [non_interactive_tags: ~w(div span li td tr img p section article)],
    explanations: [
      check: """
      Flags `phx-click` on non-interactive elements such as `div`, `span`,
      and `li` when any of three things is missing: a `role` for screen
      readers, a `tabindex` for keyboard focus, or a `phx-keydown` or
      `phx-keyup` handler to activate the element.

      Before:

          <div phx-click="open">Details</div>

      After:

          <button type="button" phx-click="open">Details</button>

      or, when the element must stay a `div`:

          <div role="button" tabindex="0" phx-click="open" phx-keydown="open" phx-key="Enter">
            Details
          </div>

      `phx-window-keydown` listens on the window. It neither makes the
      element focusable nor handles keys on the element itself. The check
      skips elements with `{@rest}` because the spread may supply the
      missing attributes.
      """,
      params: [
        non_interactive_tags: "HTML tags that are not interactive by default."
      ]
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph
  alias Soundcheck.Heex.Node
  alias Soundcheck.Heex.Walker
  alias Soundcheck.Rules.Helpers

  # Each entry is a missing item's phrase and the attributes that supply it.
  # `phx-window-keydown` listens on the window, so it supplies none of them.
  @requirements [
    {"a `role`", ["role"]},
    {"a `tabindex`", ["tabindex"]},
    {"a `phx-keydown` or `phx-keyup` handler", ["phx-keydown", "phx-keyup"]}
  ]

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, params) do
    for template <- graph.templates,
        %Node.Element{kind: :html, tag: tag, attrs: attrs} = element <-
          Walker.elements(template.root),
        tag in Keyword.fetch!(params, :non_interactive_tags),
        Helpers.attr?(element, "phx-click"),
        # A spread such as `{@rest}` may supply any of them.
        not Helpers.attr?(element, :root),
        missing = missing(attrs),
        missing != [],
        additions = Enum.join(missing, " and ") do
      Diagnostic.new(
        __MODULE__,
        element.open_span,
        "`<#{tag} phx-click>` lacks keyboard or screen reader support; use a `<button>`, " <>
          "or add #{additions}.",
        anchor: Anchors.for_template(graph, template, element.open_span)
      )
    end
  end

  defp missing(attrs) do
    names = Enum.map(attrs, & &1.name)

    for {phrase, supplying} <- @requirements,
        not Enum.any?(supplying, &(&1 in names)),
        do: phrase
  end
end
