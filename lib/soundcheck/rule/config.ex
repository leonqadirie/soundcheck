defmodule Soundcheck.Rule.Config do
  @moduledoc false
  # Credo and the standalone runner resolve a check's params here, so both
  # see the same defaults and the same strict precedence. Each entry point
  # selects checks its own way.

  @doc """
  Returns `check`'s params: its defaults overridden by `configured`.
  A `strict_override` of `true` enables strict mode whatever the check
  sets; `false` keeps the check's setting.

  `configured` passes through, so Credo's own params such as `priority`
  and `exit_status` reach `Credo.Check.format_issue/3`.
  """
  @spec resolve(module(), keyword(), boolean()) :: keyword()
  def resolve(check, configured, strict_override \\ false) do
    check.param_defaults()
    |> Keyword.merge(configured)
    |> Keyword.update(:strict, strict_override, &(&1 or strict_override))
  end
end
