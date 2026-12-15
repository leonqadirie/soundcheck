defmodule Soundcheck.ReportingTest do
  use ExUnit.Case, async: true

  alias Soundcheck.Baseline
  alias Soundcheck.Check.Design.UnusedHook
  alias Soundcheck.Check.Warning.HookWithoutId
  alias Soundcheck.Diagnostic
  alias Soundcheck.Reporting
  alias Soundcheck.Span
  alias Soundcheck.Suppression

  @message "This `<div>` has `phx-hook` but no `id`, so LiveView never mounts the hook."

  # The same template finding, once per module that renders it: identical
  # but for the anchor, so they share a fingerprint key and differ in
  # ordinal.
  defp finding(line, anchor_file) do
    Diagnostic.new(
      HookWithoutId,
      Span.new("lib/shared.html.heex", {line, 1}, {line, 5}),
      @message,
      anchor: Span.new(anchor_file, {3, 1}, {3, 9})
    )
  end

  defp no_directives(_file), do: []

  @tag :tmp_dir
  test "exclusions hide findings without shifting the ordinals of the rest", %{tmp_dir: tmp_dir} do
    kept = finding(20, "lib/page.ex")

    [first, second] =
      Reporting.report([finding(10, "lib/legacy/old.ex"), kept], directives: &no_directives/1)

    [visible] =
      Reporting.report([finding(10, "lib/legacy/old.ex"), kept],
        directives: &no_directives/1,
        excluded_paths: %{HookWithoutId => ["lib/legacy"]}
      )

    assert visible.primary.start == {20, 1}
    assert visible.fingerprint == second.fingerprint
    refute visible.fingerprint == first.fingerprint

    # A baseline written from the visible finding silences it in a run
    # that applies no exclusion.
    path = Path.join(tmp_dir, "baseline.exs")
    File.write!(path, Baseline.render([visible]))

    assert [%{primary: %{start: {10, 1}}}] =
             Reporting.report([finding(10, "lib/legacy/old.ex"), kept],
               directives: &no_directives/1,
               baseline: Baseline.load(path)
             )
  end

  test "suppression comes before fingerprinting, and loads each file's directives once" do
    test_pid = self()

    directives = fn file ->
      send(test_pid, {:loaded, file})

      if file == "lib/shared.html.heex",
        do: Suppression.directives("<%!-- soundcheck:disable-next-line SC1003 --%>\n"),
        else: []
    end

    [first, second] = [finding(2, "lib/page.ex"), finding(5, "lib/page.ex")]
    [reported] = Reporting.report([first, second], directives: directives)

    assert reported.primary.start == {5, 1}
    # Ordinal 0: the suppressed finding does not count.
    assert reported.fingerprint == hd(Baseline.fingerprint([second])).fingerprint

    assert_received {:loaded, "lib/shared.html.heex"}
    assert_received {:loaded, "lib/page.ex"}
    refute_received {:loaded, _file}
  end

  test "exclusions match the anchor file, or the relative primary file without an anchor" do
    js = Path.expand("assets/js/app.js")

    unanchored =
      Diagnostic.new(UnusedHook, Span.new(js, {6, 3}, {6, 9}), "Hook `Unused` is unused.",
        anchor: nil
      )

    anchored = finding(10, "lib/page.ex")

    assert Reporting.file(unanchored) == "assets/js/app.js"
    assert Reporting.file(anchored) == "lib/page.ex"

    report = fn excluded ->
      Reporting.report([unanchored, anchored],
        directives: &no_directives/1,
        excluded_paths: excluded
      )
    end

    assert [^anchored] =
             report.(%{UnusedHook => ["assets/js"]}) |> Enum.map(&%{&1 | fingerprint: nil})

    assert [_unanchored] = report.(%{HookWithoutId => ["lib"]})
    # The primary file of a template finding does not decide.
    assert [_, _] = report.(%{HookWithoutId => [~r/\.heex$/]})
    # A rule without an entry hides nothing.
    assert [_, _] = report.(%{})
  end

  test "exclusions match an absolute anchor by its relative spelling, and absolute entries too" do
    absolute = finding(10, Path.expand("lib/legacy/old.ex"))
    relative = finding(20, "lib/legacy/old.ex")

    for entry <- ["lib/legacy/old.ex", "lib/legacy", ~r"^lib/legacy/", Path.expand("lib/legacy")] do
      assert Reporting.report([absolute, relative],
               directives: &no_directives/1,
               excluded_paths: %{HookWithoutId => [entry]}
             ) == [],
             "#{inspect(entry)} left a finding"
    end
  end

  # Stands in for a project checked out under a `test` directory with an
  # absolute glob or JavaScript root: the entries match only the absolute
  # path's parent directories.
  test "relative entries never match the directories above the working directory" do
    parent = Path.basename(File.cwd!())

    anchored = finding(10, Path.expand("lib/page.ex"))

    unanchored =
      Diagnostic.new(
        UnusedHook,
        Span.new(Path.expand("assets/js/app.js"), {6, 3}, {6, 9}),
        "Hook `Unused` is unused.",
        anchor: nil
      )

    for entry <- [parent, ~r"/#{parent}/"] do
      excluded = %{HookWithoutId => [entry], UnusedHook => [entry]}

      assert [_, _] =
               Reporting.report([anchored, unanchored],
                 directives: &no_directives/1,
                 excluded_paths: excluded
               ),
             "#{inspect(entry)} hid a finding"
    end
  end
end
