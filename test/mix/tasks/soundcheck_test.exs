defmodule Mix.Tasks.SoundcheckTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Shell.Process, as: ProcessShell
  alias Mix.Tasks.Soundcheck, as: SoundcheckTask
  alias Soundcheck.Baseline

  @js_dir "test/support/fixtures/assets/js"

  @fixture_args [
    "--no-compile",
    "--path",
    "test/support/fixtures/events.ex",
    "--js-path",
    @js_dir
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
    assert "SC0101" in Enum.map(entries, & &1["id"])

    assert %{"location" => %{"file" => "test/support/fixtures/assets/js/hooks/extra.js"}} =
             Enum.find(entries, &(&1["id"] == "SC1002"))
  end

  test "--only selects checks by id" do
    {_status, output} = run_task(["--only", "SC1002", "--format", "json" | @fixture_args])
    assert output |> JSON.decode!() |> Enum.map(& &1["id"]) |> Enum.uniq() == ["SC1002"]
  end

  test "exits 0 without findings" do
    {status, output} = run_task(["--only", "SC0104" | @fixture_args])
    assert status == 0
    assert output =~ "soundcheck: 0 findings"
  end

  describe "text colour" do
    @text_args ["--only", "SC0101" | @fixture_args]

    # Pin ANSI and NO_COLOR so the terminal running the suite cannot change
    # the result.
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
      assert output =~ "SC0101"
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

      assert File.read!(path) =~ "SC0101"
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

  # Use the project's default roots because baseline writes reject path
  # flags. The suite already compiled both fixture modules.
  defp in_project(tmp_dir, fun) do
    File.mkdir_p!(Path.join(tmp_dir, "lib"))
    File.mkdir_p!(Path.join(tmp_dir, "assets"))

    for file <- ~w(events.ex connected.ex),
        do: File.cp!("test/support/fixtures/#{file}", Path.join([tmp_dir, "lib", file]))

    File.cp_r!("test/support/fixtures/assets/js", Path.join(tmp_dir, "assets/js"))
    File.cd!(tmp_dir, fun)
  end

  @write ["--all", "--no-compile", "--write-baseline"]

  describe "a run that would check less than asked" do
    @tag :tmp_dir
    test "stops when a path or config the command line names does not exist",
         %{tmp_dir: tmp_dir} do
      config = Path.join(tmp_dir, "credo.exs")
      File.write!(config, ~s(%{configs: [%{name: "default", checks: []}]}))
      js_dir = Path.join(tmp_dir, "no_js")
      File.mkdir_p!(Path.join(js_dir, "sub"))
      File.write!(Path.join(js_dir, "sub/app.css"), "")
      File.mkdir_p!(Path.join(js_dir, "fake.js"))

      for {args, message} <- [
            {["--path", "nope/**/*.ex"], ~s(Elixir path "nope/**/*.ex" matches no files)},
            {["--js-path", "nope"], ~s(JavaScript path "nope" has no)},
            {["--js-path", js_dir], "has no .js, .ts, or .mjs files"},
            {["--config-file", "nope.exs"], ~s(config file "nope.exs" does not exist)},
            {["--config-file", config, "--config-name", "nope"], ~s(no config named "nope")},
            {["--config-name", "nope"], ~s(".credo.exs" has no config named "nope")},
            # What an unquoted glob becomes after shell expansion.
            {["test/support/fixtures/connected.ex"], "unexpected arguments"},
            {["--only", ""], "--only names no check ids"},
            {["--only", ","], "--only names no check ids"}
          ] do
        assert_raise Mix.Error, Regex.compile!(Regex.escape(message)), fn ->
          run_task(@fixture_args ++ args)
        end
      end
    end

    @tag :tmp_dir
    test "stops when the config's paths or js_paths match nothing", %{tmp_dir: tmp_dir} do
      config = Path.join(tmp_dir, "credo.exs")

      for {params, message} <- [
            {~s(js_paths: ["nope"]), ~s(JavaScript path "nope" has no)},
            {~s(paths: ["nope/**/*.ex"]), ~s(Elixir path "nope/**/*.ex" matches no files)},
            {~s(paths: []), "the Soundcheck plugin's paths is empty"}
          ] do
        File.write!(config, """
        %{configs: [%{name: "default", plugins: [{Soundcheck, [#{params}]}]}]}
        """)

        assert_raise Mix.Error, Regex.compile!(Regex.escape(message)), fn ->
          run_task(["--config-file", config, "--no-compile"])
        end
      end
    end

    @tag :tmp_dir
    test "exits 2 when a file does not parse, even without findings", %{tmp_dir: tmp_dir} do
      broken = Path.join(tmp_dir, "broken.ex")
      File.write!(broken, "defmodule Broken do")

      assert {2, output} = run_task(["--only", "SC0104", "--path", broken | @fixture_args])
      assert output =~ "soundcheck: 0 findings"
      assert_received {:mix_shell, :error, ["soundcheck: skipped " <> _ = warning]}
      assert warning =~ "does not parse"

      assert {2, output} = run_task(["--only", "SC0101", "--path", broken | @fixture_args])
      assert output =~ "SC0101"
    end

    @tag :tmp_dir
    test "exits 2 when an Elixir file cannot be read, even with findings", %{tmp_dir: tmp_dir} do
      directory = Path.join(tmp_dir, "directory.ex")
      File.mkdir_p!(directory)

      assert {2, output} = run_task(["--only", "SC0101", "--path", directory | @fixture_args])
      assert output =~ "SC0101"
      assert_received {:mix_shell, :error, ["soundcheck: skipped " <> warning]}
      assert warning =~ "directory.ex: it cannot be read"
    end

    @tag :tmp_dir
    test "exits 2 on a broken colocated template and keeps the baseline",
         %{tmp_dir: tmp_dir} do
      in_project(tmp_dir, fn ->
        {0, _output} = run_task(@write)
        recorded = File.read!(Baseline.default_path())

        File.write!(
          "lib/page_live.ex",
          "defmodule Demo.PageLive do\n  use Phoenix.LiveView\nend\n"
        )

        File.ln_s!("missing.heex", "lib/page_live.html.heex")

        assert_raise Mix.Error, ~r/fix the skipped files/, fn -> run_task(@write) end
        assert_received {:mix_shell, :error, ["soundcheck: skipped " <> warning]}
        assert warning =~ "page_live.html.heex: it cannot be read"
        assert {2, _output} = run_task(["--all", "--no-compile"])
        assert File.read!(Baseline.default_path()) == recorded
      end)
    end

    @tag :tmp_dir
    test "exits 2 when a JavaScript file cannot be read, even without findings",
         %{tmp_dir: tmp_dir} do
      js_dir = Path.join(tmp_dir, "js")
      File.cp_r!(@js_dir, js_dir)
      # A directory named like a source file matches the scan but cannot be read.
      File.mkdir_p!(Path.join(js_dir, "unreadable.js"))
      args = @fixture_args -- ["--js-path", @js_dir]

      assert {2, output} = run_task(["--only", "SC0104", "--js-path", js_dir | args])
      assert output =~ "soundcheck: 0 findings"
      assert_received {:mix_shell, :error, ["soundcheck: skipped " <> warning]}
      assert warning =~ "unreadable.js: it cannot be read"
    end

    @tag :tmp_dir
    test "--write-baseline leaves the baseline untouched when a file cannot be read",
         %{tmp_dir: tmp_dir} do
      in_project(tmp_dir, fn ->
        {0, _output} = run_task(@write)
        recorded = File.read!(Baseline.default_path())

        File.mkdir_p!("assets/js/unreadable.js")

        assert_raise Mix.Error, ~r/fix the skipped files/, fn -> run_task(@write) end
        assert_received {:mix_shell, :error, ["soundcheck: skipped " <> warning]}
        assert warning =~ "unreadable.js: it cannot be read"
        assert File.read!(Baseline.default_path()) == recorded
      end)
    end
  end

  @tag :tmp_dir
  test "a written baseline silences the recorded findings", %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      {0, output} = run_task(["--baseline", "custom.exs" | @write])
      assert output =~ "recorded"
      refute File.exists?(Baseline.default_path())

      assert {0, output} = run_task(["--all", "--no-compile", "--baseline", "custom.exs"])
      assert output =~ "soundcheck: 0 findings"

      assert {1, _output} = run_task(["--all", "--no-compile", "--no-baseline"])
    end)
  end

  @tag :tmp_dir
  test "a narrowed run leaves the baseline as a full run wrote it", %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      {0, _output} = run_task(@write)
      recorded = File.read!(Baseline.default_path())
      entries = Baseline.entries(Baseline.default_path())

      # Seed two stale entries. `--only` should replace the selected check's
      # entry and preserve the other check's JavaScript entry.
      stale_sc101 = {"SC0101", "lib/events.ex", "0000000000000000"}
      stale_sc1002 = {"SC1002", "assets/js/app.js", "0000000000000000"}

      File.write!(
        Baseline.default_path(),
        Baseline.render([], [stale_sc101, stale_sc1002 | entries])
      )

      {0, output} = run_task(["--only", "SC0101" | @write])
      assert output =~ "kept"
      assert Baseline.entries(Baseline.default_path()) == Enum.sort([stale_sc1002 | entries])
      seeded = File.read!(Baseline.default_path())

      # Omitting events.ex would make Chart and InfiniteScroll look unused.
      # Reject overrides even if they happen to cover the project.
      for args <- [
            ["--path", "lib/connected.ex"],
            ["--path", "lib/events.ex", "--path", "lib/connected.ex"],
            ["--js-path", "assets/js"]
          ] do
        assert_raise Mix.Error, ~r/remove --path and --js-path/, fn ->
          run_task(@write ++ args)
        end

        assert File.read!(Baseline.default_path()) == seeded
      end

      {0, _output} = run_task(@write)
      assert File.read!(Baseline.default_path()) == recorded
    end)
  end

  @tag :tmp_dir
  test "configured paths and js_paths replace the defaults, also for --write-baseline",
       %{tmp_dir: tmp_dir} do
    in_project(tmp_dir, fn ->
      {0, _output} = run_task(@write)
      in_lib = Baseline.entries(Baseline.default_path())

      # Leave decoys under both defaults so merging rather than replacing
      # the roots produces extra findings.
      File.rename!("lib", "src")
      File.mkdir_p!("lib")
      File.cp!("src/events.ex", "lib/events.ex")
      File.mkdir_p!("assets/vendor")
      File.rename!("assets/js", "assets/vendor/hooks")
      File.cp_r!("assets/vendor/hooks", "assets/js")

      File.write!(".credo.exs", """
      %{configs: [%{name: "default", plugins: [{Soundcheck, [
        paths: ["src/**/*.ex"], js_paths: ["assets/vendor/hooks"]
      ]}]}]}
      """)

      {0, _output} = run_task(@write)
      in_src = Baseline.entries(Baseline.default_path())

      assert in_src != []
      assert Enum.map(in_src, &elem(&1, 0)) == Enum.map(in_lib, &elem(&1, 0))

      for {_id, file, _fingerprint} <- in_src,
          do: assert(String.starts_with?(file, ["src/", "assets/vendor/hooks/"]))

      assert {0, output} = run_task(["--all", "--no-compile"])
      assert output =~ "soundcheck: 0 findings"

      for {args, dirs} <- [
            {["--path", "src/events.ex"], ["src/", "assets/vendor/hooks/"]},
            {["--js-path", "assets/js"], ["src/", "assets/js/"]}
          ] do
        {1, output} =
          run_task(["--all", "--no-compile", "--no-baseline", "--format", "json" | args])

        files =
          for %{"location" => %{"file" => file}} <- JSON.decode!(output), uniq: true, do: file

        assert Enum.all?(files, &String.starts_with?(&1, dirs))
        for dir <- dirs, do: assert(Enum.any?(files, &String.starts_with?(&1, dir)))
      end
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
    messages = for %{"id" => "SC0101", "message" => message} <- entries, do: message

    assert Enum.any?(messages, &(&1 =~ "incr"))
    refute Enum.any?(messages, &(&1 =~ "missing"))
    refute Enum.any?(entries, &(&1["id"] == "SC0103"))
  end

  # Without configuration, an explicit path under `test/` reports there.
  # A configured exclusion hides findings whichever spelling the path has.
  @tag :tmp_dir
  test "honors configured excluded_paths for relative and absolute --path", %{tmp_dir: tmp_dir} do
    config = Path.join(tmp_dir, "credo.exs")
    events = "test/support/fixtures/events.ex"
    args = ["--only", "SC0101", "--format", "json", "--no-baseline", "--js-path", @js_dir]

    sc101 = fn extra ->
      {_status, output} = run_task(args ++ extra)
      Enum.count(JSON.decode!(output), &(&1["id"] == "SC0101"))
    end

    assert sc101.(["--path", events]) > 0
    assert sc101.(["--path", Path.expand(events)]) > 0

    for entry <- [inspect(events), ~s(~r"^test/"), inspect(Path.expand(events))],
        path <- [events, Path.expand(events)] do
      File.write!(config, """
      %{configs: [%{name: "default", checks: [
        {Soundcheck.Check.Warning.UnhandledEvent, [excluded_paths: [#{entry}]]}
      ]}]}
      """)

      assert sc101.(["--config-file", config, "--path", path]) == 0,
             "#{entry} did not hide findings under --path #{path}"
    end
  end

  # Compiler output reaches standard output only from a real `mix` process.
  @tag :tmp_dir
  test "a structured report stays parseable when the build is stale", %{tmp_dir: tmp_dir} do
    File.mkdir_p!(Path.join(tmp_dir, "lib"))

    File.write!(Path.join(tmp_dir, "mix.exs"), """
    defmodule Stale.MixProject do
      use Mix.Project
      def project, do: [app: :stale, version: "0.1.0", prune_code_paths: false]
    end
    """)

    paths = Enum.flat_map(Path.wildcard("_build/test/lib/*/ebin"), &["-pa", Path.expand(&1)])

    for {format, expected} <- [{"json", "[]"}, {"sarif", ~s("version": "2.1.0")}] do
      File.write!(Path.join(tmp_dir, "lib/stale.ex"), "# #{format}\ndefmodule Stale do\nend\n")
      stderr = Path.join(tmp_dir, "stderr")
      command = ~s(exec elixir "$@" 2> "$STDERR")
      args = paths ++ ["-S", "mix", "soundcheck", "--format", format]

      {stdout, 0} =
        System.cmd("sh", ["-c", command, "sh" | args],
          cd: tmp_dir,
          env: [{"STDERR", stderr}, {"MIX_ENV", "dev"}]
        )

      assert File.read!(stderr) =~ "Compiling 1 file"
      assert stdout =~ expected
      assert {:ok, _report} = JSON.decode(stdout)
    end
  end

  @tag :tmp_dir
  test "writes to --output", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "soundcheck.sarif")
    _ = capture_io(fn -> run_task(["--format", "sarif", "--output", path | @fixture_args]) end)

    assert %{"version" => "2.1.0"} = path |> File.read!() |> JSON.decode!()
  end
end
