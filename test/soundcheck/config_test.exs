defmodule Soundcheck.ConfigTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Config
  alias Soundcheck.Rules.Events.UnhandledEvent
  alias Soundcheck.Rules.Hooks.UndefinedHook
  alias Soundcheck.Rules.Hooks.UnusedHook

  # `.credo.exs` names the rules' Credo checks; `Config` keys them by rule.
  test "reads soundcheck rules and plugin params from a checks map" do
    data = %{
      configs: [
        %{name: "ci", checks: []},
        %{
          name: "default",
          plugins: [{OtherPlugin, []}, {Soundcheck, [js_paths: ["web/js"]]}],
          checks: %{
            enabled: [{Credo.Check.Readability.ModuleDoc, []}],
            extra: [
              {Soundcheck.Check.Warning.UnhandledEvent, [ignore_events: ["ping"]]},
              {Soundcheck.Check.Design.UnusedHook, []},
              {Soundcheck.Check.Warning.NoSuchCheck, []}
            ],
            disabled: [{Soundcheck.Check.Warning.UndefinedHook, []}]
          }
        }
      ]
    }

    {:ok, config} = Config.from_data(data, "default")

    assert config.plugin == [js_paths: ["web/js"]]
    assert Config.params(config, UnhandledEvent) == [ignore_events: ["ping"]]

    assert config.rules == %{
             UnhandledEvent => [ignore_events: ["ping"]],
             UnusedHook => [],
             UndefinedHook => false
           }
  end

  test "reads a plain checks list" do
    {:ok, config} =
      Config.from_data(
        %{
          configs: [%{name: "default", checks: [{Soundcheck.Check.Warning.UndefinedHook, false}]}]
        },
        "default"
      )

    assert config.rules == %{UndefinedHook => false}
  end

  test "reads a one-element entry as Credo does, with `disabled` winning" do
    for checks <- [
          [{Soundcheck.Check.Design.UnusedHook}],
          %{enabled: [{Soundcheck.Check.Design.UnusedHook}]},
          %{extra: [{Soundcheck.Check.Design.UnusedHook}]}
        ] do
      {:ok, config} =
        Config.from_data(%{configs: [%{name: "default", checks: checks}]}, "default")

      assert config.rules == %{UnusedHook => []}
    end

    checks = %{
      extra: [{Soundcheck.Check.Warning.UndefinedHook}],
      disabled: [{Soundcheck.Check.Warning.UndefinedHook}]
    }

    {:ok, config} = Config.from_data(%{configs: [%{name: "default", checks: checks}]}, "default")
    assert config.rules == %{UndefinedHook => false}
  end

  test "selected/2 adds enabled rules and removes disabled ones" do
    config = %Config{rules: %{UnusedHook => [], UndefinedHook => false}, plugin: []}

    assert Config.selected(config, [UnhandledEvent, UndefinedHook]) == [
             UnhandledEvent,
             UnusedHook
           ]
  end

  test "reports a missing file or config name" do
    assert Config.read("does/not/exist.exs") == {:error, :no_file}
    assert Config.from_data(%{configs: []}, "default") == {:error, :no_config}
    assert Config.from_data(%{configs: [%{name: "ci"}]}, "default") == {:error, :no_config}
  end
end
