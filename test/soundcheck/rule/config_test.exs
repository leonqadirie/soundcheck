defmodule Soundcheck.Rule.ConfigTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Check.Warning.UnhandledEvent
  alias Soundcheck.PathFilter
  alias Soundcheck.Rule

  test "configured params override the check's defaults and pass Credo's own params through" do
    params = Rule.Config.resolve(UnhandledEvent, ignore_events: ["ping"], priority: :high)

    assert params[:ignore_events] == ["ping"]
    assert params[:priority] == :high
    assert inspect(params[:excluded_paths]) == inspect(PathFilter.default_excluded_paths())
    assert params[:strict] == false
  end

  test "a strict override enables strict mode; its absence keeps the check's setting" do
    for {configured, override, strict?} <- [
          {[], false, false},
          {[], true, true},
          {[strict: true], false, true},
          {[strict: false], true, true}
        ] do
      assert Rule.Config.resolve(UnhandledEvent, configured, override)[:strict] == strict?
    end
  end
end
