defmodule Soundcheck.Rule.Config do
  @moduledoc false
  # Credo and the standalone runner resolve a rule's params here, so both
  # see the same defaults and the same strict precedence. Each entry point
  # selects rules its own way.

  alias Soundcheck.Rules

  @doc """
  Merges `configured` over the rule's defaults. Only SC0001 receives the
  catalog's ids and names as `:rule_selectors`, and its
  `:former_ids`, for validating suppressions.
  A `strict_override` of `true` enables strict mode whatever the rule
  sets; `false` keeps the rule's setting.

  `configured` passes through, so Credo's own params such as `priority`
  and `exit_status` reach `Credo.Check.format_issue/3`.
  """
  @spec resolve(module(), keyword(), boolean()) :: keyword()
  def resolve(rule, configured, strict_override \\ false) do
    rule.param_defaults()
    |> Keyword.merge(configured)
    |> Keyword.update(:strict, strict_override, &(&1 or strict_override))
    |> add_selectors(rule)
  end

  defp add_selectors(params, Rules.Meta.InvalidSuppression),
    do:
      params
      |> Keyword.put(:rule_selectors, Rules.selectors())
      |> Keyword.put(:former_ids, Rules.former_ids())

  defp add_selectors(params, _rule), do: params
end
