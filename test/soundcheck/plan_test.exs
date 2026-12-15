defmodule Soundcheck.PlanTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Baseline
  alias Soundcheck.Config
  alias Soundcheck.Plan
  alias Soundcheck.Rule
  alias Soundcheck.Rules
  alias Soundcheck.Rules.Events.UnhandledEvent
  alias Soundcheck.Rules.Hooks.UndefinedHook
  alias Soundcheck.Rules.Hooks.UnusedHook

  @config %Config{
    rules: %{
      UnhandledEvent => [ignore_events: ["ping"], strict: true],
      UnusedHook => [excluded_paths: ["lib/legacy"]],
      UndefinedHook => false
    },
    plugin: [paths: ["src/**/*.ex"], js_paths: ["assets/hooks"]]
  }

  defp resolve!(cli, config \\ @config) do
    {:ok, plan} = Plan.resolve(config, cli)
    plan
  end

  test "selects the defaults with config changes, every check with :all, or exactly :only" do
    assert resolve!([]).rules == Config.selected(@config, Rules.defaults())
    assert UnusedHook in resolve!([]).rules
    refute UndefinedHook in resolve!([]).rules

    assert resolve!(all: true).rules == Rules.all()
    assert resolve!(all: true, only: ["SC1002"]).rules == [UnusedHook]

    assert Plan.resolve(@config, only: ["SC1002", "SC999"]) ==
             {:error, {:unknown_checks, ["SC999"]}}
  end

  test "params come from the config whichever option selected the check" do
    plan = resolve!(only: ["SC0101", "SC1001"])

    assert plan.params[UnhandledEvent][:ignore_events] == ["ping"]
    assert plan.params[UnhandledEvent][:strict]
    # The config disables SC1001, which supplies no overrides when selected.
    assert plan.params[UndefinedHook] == Rule.Config.resolve(UndefinedHook, excluded_paths: [])
    assert plan.needs == Rule.needs(plan.rules)
  end

  test "excluded_paths defaults to none; an explicit setting stays" do
    plan = resolve!(all: true)

    assert plan.params[UnhandledEvent][:excluded_paths] == []
    assert plan.params[UnusedHook][:excluded_paths] == ["lib/legacy"]
  end

  test "--strict enables strict mode for every check; without it each check keeps its setting" do
    assert resolve!(all: true, strict: true).params |> Map.values() |> Enum.all?(& &1[:strict])

    plan = resolve!(all: true)
    assert plan.params[UnhandledEvent][:strict]
    refute plan.params[UnusedHook][:strict]
  end

  test "command-line roots replace the plugin's, which replace the defaults" do
    assert %{paths: ["src/**/*.ex"], js_paths: ["assets/hooks"]} =
             resolve!(paths: [], js_paths: [])

    assert %{paths: ["lib/a.ex"], js_paths: ["js"]} =
             resolve!(paths: ["lib/a.ex"], js_paths: ["js"])

    assert %{paths: nil, js_paths: nil} = resolve!([], %Config{})
  end

  test "baseline settings: read the default or chosen file, none with --no-baseline, write without reading" do
    default = Baseline.default_path()

    assert %{baseline: ^default, write_baseline: nil} = resolve!([])
    assert %{baseline: "b.exs", write_baseline: nil} = resolve!(baseline: "b.exs")
    assert %{baseline: nil, write_baseline: nil} = resolve!(no_baseline: true)
    assert %{baseline: nil, write_baseline: ^default} = resolve!(write_baseline: true)

    assert %{baseline: nil, write_baseline: "b.exs"} =
             resolve!(write_baseline: true, baseline: "b.exs")
  end

  test "new/1 keeps Runner.run/1's options and rejects unknown ones" do
    plan = Plan.new(rules: [UnhandledEvent], rule_params: %{UnhandledEvent => [strict: true]})

    assert plan.params[UnhandledEvent][:strict]
    assert plan.params[UnhandledEvent][:excluded_paths] == []
    assert plan.baseline == Baseline.default_path()
    assert_raise ArgumentError, ~r/unknown keys \[:path\]/, fn -> Plan.new(path: []) end
  end
end
