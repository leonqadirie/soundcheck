defmodule Soundcheck.Analysis.Anchors do
  @moduledoc false
  # Credo needs an Elixir location for template issues. Use the sigil
  # itself, the `embed_templates` call or the colocated LiveView's
  # `defmodule` line.

  alias Soundcheck.Graph
  alias Soundcheck.Heex.Template
  alias Soundcheck.Span

  @spec for_template(Graph.t(), Template.t(), Span.t()) :: Span.t()
  def for_template(_graph, %Template{origin: :sigil}, span), do: span

  def for_template(graph, %Template{owner: {module, _fun}}, span) do
    case Graph.module(graph, module) do
      nil ->
        span

      entry ->
        {line, column} =
          case entry.embed_templates do
            [%{line: line, column: column} | _] -> {line, column}
            [] -> entry.span.start
          end

        Span.new(entry.file, {line, column}, {line, column + 1})
    end
  end

  def for_template(_graph, _template, span), do: span
end
