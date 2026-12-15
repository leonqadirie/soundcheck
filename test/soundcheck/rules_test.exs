defmodule Soundcheck.RulesTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Rules

  @rules_dir Path.expand("../../lib/soundcheck/rules", __DIR__)

  test "the catalog lists every rule on disk exactly once, ordered by id" do
    on_disk =
      for path <- Path.wildcard(Path.join(@rules_dir, "*/*.ex")) do
        [domain, file] = path |> Path.relative_to(@rules_dir) |> Path.split()

        "Soundcheck.Rules.#{Macro.camelize(domain)}.#{file |> Path.rootname() |> Macro.camelize()}"
      end

    assert Enum.sort(on_disk) == Rules.all() |> Enum.map(&inspect/1) |> Enum.sort()
    assert Rules.all() == Enum.sort_by(Rules.all(), &id_number/1)
  end

  test "ids, names and Credo checks are unique" do
    for key <- [& &1.id(), & &1.name(), &Rules.credo_check/1] do
      values = Enum.map(Rules.all(), key)
      assert values == Enum.uniq(values)
    end
  end

  test "each rule's Credo check exists, runs the rule and shows its explanation" do
    for rule <- Rules.all() do
      check = Rules.credo_check(rule)

      assert check.rule() == rule
      assert check.id() == rule.id()
      assert check.category() == rule.category()
      assert check.explanations() == rule.explanations()
      assert Rules.from_credo_check(check) == rule
    end
  end

  test "from_credo_check/1 recognizes only the rules' Credo checks" do
    assert Rules.from_credo_check(Soundcheck.Check.Warning.UnhandledEvent) ==
             Rules.Events.UnhandledEvent

    assert Rules.from_credo_check(Soundcheck.Check.Warning.Renamed) == nil
    assert Rules.from_credo_check(Credo.Check.Readability.ModuleDoc) == nil
    assert Rules.from_credo_check("Soundcheck.Check.Warning.UnhandledEvent") == nil
  end

  test "fetch_ids/1 returns the rules in catalog order and the unknown ids" do
    assert Rules.fetch_ids(["SC1002", "SC101", "SC999"]) ==
             {[Rules.Events.UnhandledEvent, Rules.Hooks.UnusedHook], ["SC999"]}

    assert Rules.fetch_ids(["SC101", "SC101", "SC999", "SC999"]) ==
             {[Rules.Events.UnhandledEvent], ["SC999"]}
  end

  test "suppressions select a rule by id or by name" do
    assert "SC101" in Rules.selectors()
    assert "UnhandledEvent" in Rules.selectors()
  end

  defp id_number(rule), do: rule.id() |> String.trim_leading("SC") |> String.to_integer()
end
