defmodule Soundcheck.ParityTest do
  @moduledoc """
  Runs Credo with the plugin and the standalone runner over one project
  whose scopes agree (Credo's `files` and the standalone `paths` both
  cover `lib/`) and asserts they report the same findings with the same
  fingerprints: under strict params, suppression comments, explicit
  `excluded_paths`, JavaScript-only findings and a baseline.
  """

  use ExUnit.Case, async: false

  alias Credo.CLI.Output.Shell
  alias Mix.Tasks.Soundcheck, as: SoundcheckTask
  alias Soundcheck.Config
  alias Soundcheck.Diagnostic
  alias Soundcheck.Plan
  alias Soundcheck.Reporting
  alias Soundcheck.Runner

  @credo_config """
  %{configs: [%{
    name: "default",
    files: %{included: ["lib/"]},
    plugins: [{Soundcheck, [js_paths: ["assets/js"]]}],
    checks: %{extra: [
      {Soundcheck.Check.Warning.UnhandledEvent, [strict: true]},
      {Soundcheck.Check.Warning.HookWithoutId, [excluded_paths: ["lib/legacy"]]},
      {Soundcheck.Check.Design.UnusedHook, []}
    ]}
  }]}
  """

  @hooks """
  defmodule ParityFixtures.Hooks do
    use Phoenix.Component

    embed_templates "hooks/*"
  end
  """

  @template """
  <%!-- soundcheck:disable-next-line SC1003 -- tracked elsewhere --%>
  <div phx-hook="Chart"></div>
  <div phx-hook="Chart"></div>
  <div phx-hook="Chart"></div>
  """

  @legacy """
  defmodule ParityFixtures.Legacy do
    use Phoenix.Component

    def legacy(assigns), do: ~H'<div phx-hook="Chart"></div>'
  end
  """

  @tag :tmp_dir
  test "Credo and the standalone runner report the same findings, before and after a baseline",
       %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      credo = credo_findings()
      assert credo == standalone_findings()

      # The fixture exercises every policy step.
      ids = Enum.map(credo, & &1.id)
      assert "SC0101" in ids
      assert Enum.any?(credo, &match?(%{id: "SC0101", unverifiable: true}, &1))
      assert [%{file: "assets/js/hooks/extra.js"}] = Enum.filter(credo, &(&1.id == "SC1002"))
      hooks = Enum.filter(credo, &(&1.id == "SC1003"))

      assert [
               %{file: "lib/hooks.ex", primary: {"lib/hooks/chart.html.heex", {3, 1}}},
               %{file: "lib/hooks.ex", primary: {"lib/hooks/chart.html.heex", {4, 1}}}
             ] = hooks

      refute Enum.any?(credo, &String.starts_with?(&1.file, "lib/legacy"))

      write_baseline()
      assert credo_findings() == []
      assert standalone_findings() == []

      # The suppression comment now covers an inserted div, which frees the
      # div it covered before. Three identical findings remain with
      # ordinals 0 to 2; the baseline records 0 and 1, so both report the
      # last one.
      File.write!(
        "lib/hooks/chart.html.heex",
        String.replace(@template, ~s(--%>\n), ~s(--%>\n<div phx-hook="Chart"></div>\n),
          global: false
        )
      )

      credo = credo_findings()
      assert credo == standalone_findings()
      assert [%{id: "SC1003", primary: {"lib/hooks/chart.html.heex", {5, 1}}}] = credo
    end)
  end

  defp in_project(tmp_dir, fun) do
    File.mkdir_p!(Path.join(tmp_dir, "lib/legacy"))
    File.mkdir_p!(Path.join(tmp_dir, "lib/hooks"))
    File.mkdir_p!(Path.join(tmp_dir, "assets"))

    for file <- ~w(events.ex connected.ex),
        do: File.cp!("test/support/fixtures/#{file}", Path.join([tmp_dir, "lib", file]))

    File.cp_r!("test/support/fixtures/assets/js", Path.join(tmp_dir, "assets/js"))
    File.write!(Path.join(tmp_dir, "lib/hooks.ex"), @hooks)
    File.write!(Path.join(tmp_dir, "lib/hooks/chart.html.heex"), @template)
    File.write!(Path.join(tmp_dir, "lib/legacy/old.ex"), @legacy)
    File.write!(Path.join(tmp_dir, ".credo.exs"), @credo_config)
    File.cd!(tmp_dir, fun)
  end

  defp credo_findings do
    parent = self()

    # Credo's registered shell bypasses CaptureIO; `--strict` keeps
    # low-priority issues.
    Shell.suppress_output(fn ->
      exec = Credo.run(["--config-file", ".credo.exs", "--mute-exit-status", "--strict"])
      send(parent, {:credo_exec, exec})
    end)

    assert_received {:credo_exec, exec}

    findings =
      for %{meta: meta} <- Credo.Execution.get_issues(exec),
          diagnostic = meta[:soundcheck],
          do: finding(diagnostic)

    Enum.sort(findings)
  after
    Soundcheck.Cache.clear()
  end

  defp standalone_findings do
    {:ok, config} = Config.read()
    {:ok, plan} = Plan.resolve(config, [])

    Runner.run(plan).diagnostics |> Enum.map(&finding/1) |> Enum.sort()
  after
    Soundcheck.Cache.clear()
  end

  defp write_baseline do
    Mix.shell(Mix.Shell.Process)
    SoundcheckTask.run(["--no-compile", "--write-baseline"])
  after
    Mix.shell(Mix.Shell.IO)
  end

  defp finding(%Diagnostic{} = diagnostic) do
    %{
      id: diagnostic.id,
      file: Path.relative_to_cwd(Reporting.file(diagnostic)),
      primary: {Path.relative_to_cwd(diagnostic.primary.file), diagnostic.primary.start},
      message: diagnostic.message,
      unverifiable: Diagnostic.unverifiable?(diagnostic),
      fingerprint: diagnostic.fingerprint
    }
  end
end
