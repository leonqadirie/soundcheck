defmodule Mix.Tasks.SoundcheckTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Shell.Process, as: ProcessShell
  alias Mix.Tasks.Soundcheck, as: SoundcheckTask
  alias Soundcheck.Baseline

  @fixture_args [
    "--no-compile",
    "--path",
    "test/support/fixtures/events.ex",
    "--js-path",
    "test/support/fixtures/assets/js"
  ]

  defp run_task(args) do
    Mix.shell(ProcessShell)

    status =
      try do
        SoundcheckTask.run(args)
        0
      catch
        :exit, {:shutdown, status} -> status
      end

    output = receive_output()
    {status, output}
  after
    Mix.shell(Mix.Shell.IO)
  end

  defp receive_output(acc \\ "") do
    receive do
      {:mix_shell, :info, [text]} -> receive_output(acc <> text)
    after
      0 -> acc
    end
  end

  test "reports findings, including JavaScript-only ones, and exits 1" do
    {status, output} = run_task(["--all", "--format", "json" | @fixture_args])
    entries = JSON.decode!(output)

    assert status == 1
    assert "SC101" in Enum.map(entries, & &1["id"])

    assert %{"location" => %{"file" => "test/support/fixtures/assets/js/hooks/extra.js"}} =
             Enum.find(entries, &(&1["id"] == "SC1002"))
  end

  test "--only selects checks by id" do
    {_status, output} = run_task(["--only", "SC1002", "--format", "json" | @fixture_args])
    assert output |> JSON.decode!() |> Enum.map(& &1["id"]) |> Enum.uniq() == ["SC1002"]
  end

  test "exits 0 without findings" do
    {status, output} = run_task(["--only", "SC104" | @fixture_args])
    assert status == 0
    assert output =~ "0 findings"
  end

  describe "text colour" do
    @text_args ["--only", "SC101" | @fixture_args]

    # `mix test` leaves `:ansi_enabled` as the terminal sets it, so each test
    # pins it, and `NO_COLOR`, to the case it covers.
    defp with_terminal(ansi?, no_color, fun) do
      ansi_before = Application.fetch_env(:elixir, :ansi_enabled)
      no_color_before = System.get_env("NO_COLOR")
      Application.put_env(:elixir, :ansi_enabled, ansi?)
      if no_color, do: System.put_env("NO_COLOR", no_color), else: System.delete_env("NO_COLOR")

      try do
        fun.()
      after
        case ansi_before do
          {:ok, value} -> Application.put_env(:elixir, :ansi_enabled, value)
          :error -> Application.delete_env(:elixir, :ansi_enabled)
        end

        if no_color_before,
          do: System.put_env("NO_COLOR", no_color_before),
          else: System.delete_env("NO_COLOR")
      end
    end

    defp colored?(args) do
      {_status, output} = run_task(args)
      assert output =~ "SC101"
      output =~ "\e["
    end

    test "follows the terminal and NO_COLOR" do
      assert with_terminal(true, nil, fn -> colored?(@text_args) end)
      assert with_terminal(true, "", fn -> colored?(@text_args) end)
      refute with_terminal(true, "1", fn -> colored?(@text_args) end)
      refute with_terminal(false, nil, fn -> colored?(@text_args) end)
    end

    test "--color and --no-color override the terminal and NO_COLOR" do
      assert with_terminal(false, "1", fn -> colored?(["--color" | @text_args]) end)
      refute with_terminal(true, nil, fn -> colored?(["--no-color" | @text_args]) end)
    end

    @tag :tmp_dir
    test "a file written with --output stays plain", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "report.txt")
      with_terminal(true, nil, fn -> run_task(["--output", path | @text_args]) end)

      assert File.read!(path) =~ "SC101"
      refute File.read!(path) =~ "\e"
    end
  end

  test "rejects unknown check ids and formats" do
    assert_raise Mix.Error, ~r/Unknown check ids: SC999/, fn ->
      run_task(["--only", "SC999" | @fixture_args])
    end

    assert_raise Mix.Error, ~r/Unknown --format/, fn ->
      run_task(["--format", "xml" | @fixture_args])
    end
  end

  # A project whose default paths (`lib`, `assets/js`) hold two fixtures, so
  # a baseline write can analyze it without `--path`. The test run already
  # compiled the fixtures' modules.
  defp in_project(tmp_dir, fun) do
    File.mkdir_p!(Path.join(tmp_dir, "lib"))
    File.mkdir_p!(Path.join(tmp_dir, "assets"))

    for file <- ~w(events.ex connected.ex),
        do: File.cp!("test/support/fixtures/#{file}", Path.join([tmp_dir, "lib", file]))

    File.cp_r!("test/support/fixtures/assets/js", Path.join(tmp_dir, "assets/js"))
    File.cd!(tmp_dir, fun)
  end

  @write ["--all", "--no-compile", "--write-baseline"]

  @tag :tmp_dir
  test "a written baseline silences the recorded findings", %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      {0, output} = run_task(["--baseline", "custom.exs" | @write])
      assert output =~ "recorded"
      refute File.exists?(Baseline.default_path())

      assert {0, output} = run_task(["--all", "--no-compile", "--baseline", "custom.exs"])
      assert output =~ "0 findings"

      assert {1, _output} = run_task(["--all", "--no-compile", "--no-baseline"])
    end)
  end

  @tag :tmp_dir
  test "a narrowed run leaves the baseline as a full run wrote it", %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      {0, _output} = run_task(@write)
      recorded = File.read!(Baseline.default_path())
      entries = Baseline.entries(Baseline.default_path())

      # Entries no run reproduces: one of the check --only runs, one in
      # JavaScript of a check it does not run.
      stale_sc101 = {"SC101", "lib/events.ex", "0000000000000000"}
      stale_sc1002 = {"SC1002", "assets/js/app.js", "0000000000000000"}

      File.write!(
        Baseline.default_path(),
        Baseline.render([], [stale_sc101, stale_sc1002 | entries])
      )

      {0, output} = run_task(["--only", "SC101" | @write])
      assert output =~ "kept"
      assert Baseline.entries(Baseline.default_path()) == Enum.sort([stale_sc1002 | entries])
      seeded = File.read!(Baseline.default_path())

      # A run over lib/connected.ex alone misses the template in
      # lib/events.ex that uses the Chart and InfiniteScroll hooks, so it
      # would record both as unused. A --path naming every file looks the same
      # to the task, so it is refused too.
      for paths <- [["lib/connected.ex"], ["lib/events.ex", "lib/connected.ex"]] do
        args = @write ++ Enum.flat_map(paths, &["--path", &1])
        assert_raise Mix.Error, ~r/remove --path/, fn -> run_task(args) end
        assert File.read!(Baseline.default_path()) == seeded
      end

      {0, _output} = run_task(@write)
      assert File.read!(Baseline.default_path()) == recorded
    end)
  end

  @tag :tmp_dir
  test "--write-baseline leaves the baseline untouched when a file does not parse",
       %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      {0, _output} = run_task(@write)
      recorded = File.read!(Baseline.default_path())

      File.write!("lib/broken.ex", "defmodule Broken do")
      assert_raise Mix.Error, ~r/baseline not written/, fn -> run_task(@write) end

      assert File.read!(Baseline.default_path()) == recorded
    end)
  end

  @tag :tmp_dir
  test "applies check selection and params from .credo.exs", %{tmp_dir: tmp_dir} do
    config = Path.join(tmp_dir, "credo.exs")

    File.write!(config, """
    %{configs: [%{name: "default", checks: [
      {Soundcheck.Check.Warning.UnhandledEvent, [ignore_events: [~r/missing/]]},
      {Soundcheck.Check.Warning.UnhandledHookEvent, false}
    ]}]}
    """)

    {_status, output} =
      run_task(["--format", "json", "--no-baseline", "--config-file", config | @fixture_args])

    entries = JSON.decode!(output)
    messages = for %{"id" => "SC101", "message" => message} <- entries, do: message

    assert Enum.any?(messages, &(&1 =~ "incr"))
    refute Enum.any?(messages, &(&1 =~ "missing"))
    refute Enum.any?(entries, &(&1["id"] == "SC103"))
  end

  @tag :tmp_dir
  test "writes to --output", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "soundcheck.sarif")
    _ = capture_io(fn -> run_task(["--format", "sarif", "--output", path | @fixture_args]) end)

    assert %{"version" => "2.1.0"} = path |> File.read!() |> JSON.decode!()
  end
end
