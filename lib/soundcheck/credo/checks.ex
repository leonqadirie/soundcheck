defmodule Soundcheck.Credo.Checks do
  @moduledoc false
  # Defines the Credo check of every rule in `Soundcheck.Rules`, under the
  # name `Soundcheck.Rules.credo_check/1` gives it. Each check is a thin
  # `Soundcheck.Credo.Adapter`; the rule stays the only source of its
  # metadata, params and explanation.

  alias Soundcheck.Rules

  @doc "The Credo check of every rule, ordered by rule id."
  @spec all() :: [module()]
  def all, do: Enum.map(Rules.all(), &Rules.credo_check/1)

  @doc "The `checks: %{extra: [...]}` entries for the plugin's default Credo config."
  @spec config() :: String.t()
  def config do
    entries =
      Enum.map_join(Rules.all(), ",\n", fn rule ->
        check = Rules.credo_check(rule)
        "          {#{inspect(check)}, #{if rule.default?(), do: "[]", else: "false"}}"
      end)

    """
    %{
      configs: [
        %{
          name: "default",
          checks: %{
            extra: [
    #{entries}
            ]
          }
        }
      ]
    }
    """
  end
end

# Quoting the body puts each rule module into its `use` call as a literal,
# so the adapter reads the rule at compile time.
for rule <- Soundcheck.Rules.all() do
  Module.create(
    Soundcheck.Rules.credo_check(rule),
    quote(do: use(Soundcheck.Credo.Adapter, rule: unquote(rule))),
    Macro.Env.location(__ENV__)
  )
end
