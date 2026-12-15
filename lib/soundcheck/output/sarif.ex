defmodule Soundcheck.Output.SARIF do
  @moduledoc false
  # Keep related locations in their original files. SARIF's
  # `unicodeCodePoints` matches our columns. Use notes for unverifiable
  # findings and warnings for the rest.

  alias Soundcheck.Diagnostic
  alias Soundcheck.Output.Docs
  alias Soundcheck.Output.Encoder
  alias Soundcheck.Span

  @spec render([Diagnostic.t()], [module()]) :: String.t()
  def render(diagnostics, rules) do
    %{
      "$schema" => "https://json.schemastore.org/sarif-2.1.0.json",
      "version" => "2.1.0",
      "runs" => [
        %{
          "tool" => %{
            "driver" => %{
              "name" => "soundcheck",
              "informationUri" => Docs.root(),
              "version" => Docs.version() || "0.0.0",
              "rules" => Enum.map(rules, &rule/1)
            }
          },
          "columnKind" => "unicodeCodePoints",
          "results" => Enum.map(diagnostics, &result/1)
        }
      ]
    }
    |> Encoder.encode()
  end

  defp rule(rule) do
    %{
      "id" => rule.id(),
      "name" => rule.name(),
      "fullDescription" => %{"text" => explanation(rule)},
      "helpUri" => Docs.url(rule),
      "properties" => %{"confidence" => rule.confidence(), "tier" => rule.tier()}
    }
  end

  defp explanation(rule) do
    rule.explanations() |> Keyword.get(:check, "") |> String.trim()
  end

  defp result(%Diagnostic{} = d) do
    %{
      "ruleId" => d.id,
      "level" => if(Diagnostic.unverifiable?(d), do: "note", else: "warning"),
      "message" => %{"text" => message(d)},
      "locations" => [location(d.primary)],
      "relatedLocations" =>
        d.related
        |> Enum.with_index(1)
        |> Enum.map(fn {{span, label}, index} ->
          span |> location() |> Map.merge(%{"id" => index, "message" => %{"text" => label}})
        end),
      "properties" => %{"confidence" => d.confidence, "resolution" => resolution(d.resolution)}
    }
  end

  defp message(%Diagnostic{message: message, suggestion: nil}), do: message

  defp message(%Diagnostic{message: message, suggestion: suggestion}),
    do: "#{message} #{suggestion}"

  defp resolution(:resolved), do: "resolved"
  defp resolution({:unverifiable, reason}), do: "unverifiable: #{reason}"

  defp location(%Span{file: file, start: {line, column}, stop: {stop_line, stop_column}}) do
    %{
      "physicalLocation" => %{
        "artifactLocation" => %{"uri" => file},
        "region" => %{
          "startLine" => line,
          "startColumn" => column,
          "endLine" => stop_line,
          "endColumn" => stop_column
        }
      }
    }
  end
end
