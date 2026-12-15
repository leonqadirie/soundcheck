defmodule Soundcheck.Rules.Streams.StreamConsumedOutsideFor do
  use Soundcheck.Rule,
    id: "SC1103",
    name: "StreamConsumedOutsideFor",
    base_priority: :high,
    category: :warning,
    confidence: :high,
    tier: :syntactic,
    default: true,
    summary: "`@streams.name` passed to `Enum`, `length/1`, and other enumerating functions",
    explanations: [
      check: """
      Flags `@streams.name` passed straight to an enumerating function
      (`Enum`, `List`, `Stream`, `Map`, `MapSet`, `Keyword`, `length/1`,
      `hd/1`, `tl/1`). LiveView does not keep the full list on the server.
      Most of these calls raise at render time. `Enum.count/1` counts only
      pending inserts, so it can give the wrong total.

      Before:

          <p>{length(@streams.posts)} posts</p>

      After: keep a separate count assign.

          <p>{@post_count} posts</p>

      Allowed: `:for={{id, item} <- @streams.name}`,
      `<%= for {id, item} <- @streams.name do %>`, and passing the stream to
      a component attribute (`<.table rows={@streams.posts}>`), which
      iterates it.
      """
    ]

  alias Soundcheck.Analysis.Anchors
  alias Soundcheck.Analysis.Streams
  alias Soundcheck.Diagnostic
  alias Soundcheck.Graph

  @impl Soundcheck.Rule
  def analyze(%Graph{} = graph, _links, _params) do
    for template <- graph.templates,
        read <- Streams.enumerations(template) do
      Diagnostic.new(
        __MODULE__,
        read.span,
        "Enumerating `@streams.#{read.name}` outside a comprehension can raise or give " <>
          "the wrong result. `Enum.count/1` counts only pending inserts.",
        anchor: Anchors.for_template(graph, template, read.span)
      )
    end
  end
end
