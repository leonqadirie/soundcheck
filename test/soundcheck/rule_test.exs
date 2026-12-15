defmodule Soundcheck.RuleTest do
  use ExUnit.Case, async: true

  defp compile_rule(opts) do
    Code.compile_quoted(
      quote do
        defmodule unquote(Module.concat(__MODULE__, "Rule#{System.unique_integer([:positive])}")) do
          use Soundcheck.Rule, unquote(opts)

          @impl Soundcheck.Rule
          def analyze(_graph, _links, _params), do: []
        end
      end
    )
  end

  @valid [
    id: "SC9998",
    name: "Example",
    base_priority: :normal,
    category: :warning,
    confidence: :high,
    tier: :syntactic,
    default: false,
    summary: "Never runs",
    explanations: [check: "Never runs."]
  ]

  test "names missing options at compile time" do
    message = "use Soundcheck.Rule is missing required options: [:default, :summary]"

    assert_raise ArgumentError, message, fn ->
      compile_rule(Keyword.drop(@valid, [:default, :summary]))
    end
  end

  test "rejects needs the graph does not link" do
    message = "use Soundcheck.Rule got unknown needs: [:handlers]"

    assert_raise ArgumentError, message, fn ->
      compile_rule(Keyword.put(@valid, :needs, [:routes, :handlers]))
    end
  end

  test "rejects categories Credo does not know" do
    assert_raise ArgumentError, ~r/got category :style/, fn ->
      compile_rule(Keyword.put(@valid, :category, :style))
    end
  end

  test "requires an explanation" do
    assert_raise ArgumentError, "use Soundcheck.Rule needs explanations: [check: ...]", fn ->
      compile_rule(Keyword.put(@valid, :explanations, params: []))
    end
  end

  test "adds the shared params and the confidence and tier footer" do
    [{rule, _binary}] = compile_rule(Keyword.put(@valid, :param_defaults, ignore: []))

    assert Keyword.keys(rule.param_defaults()) == [:excluded_paths, :strict, :ignore]
    assert rule.explanations()[:check] =~ "Never runs.\nConfidence: high. Tier: syntactic"
    assert Keyword.keys(rule.explanations()[:params]) == [:excluded_paths, :strict]
  end
end
