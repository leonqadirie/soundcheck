defmodule Mix.Tasks.Soundcheck do
  @shortdoc "Runs soundcheck's LiveView checks with full multi-location output"

  @moduledoc """
  Runs soundcheck outside Credo, for what Credo cannot show: every location
  a finding involves (template, handler, JavaScript), line-level output for
  findings located only in JavaScript (such as unused hooks), and SARIF with
  related locations.

      mix soundcheck
      mix soundcheck --format sarif --output soundcheck.sarif
      mix soundcheck --all --strict

  The task compiles the project first, because semantic checks read
  compiled modules. It exits with status 1 when it reports any finding that
  is not unverifiable, and with status 2 when it skipped files, since those
  went unchecked: Elixir files that do not parse, and template and
  JavaScript files that cannot be read. It names each skipped file.

  A typo must not pass as a clean run, so the task stops with an error when
  the config's `paths` is empty, a `--path` glob (or a `paths` entry in the
  config) matches no file, a `--js-path` directory (or a `js_paths` entry
  in the config) holds no readable JavaScript, `--only` names no check, an
  argument is left over (quote `--path` globs so the shell does not expand
  them), or a `--config-file` or `--config-name` given on the command line
  does not exist.

  Text output on a terminal is coloured, and each check id links to the
  check's documentation. Setting `NO_COLOR` turns both off.
  `--color` and `--no-color` override both the terminal check and `NO_COLOR`.

  ## Options

    * `--format` - `text` (default), `json`, or `sarif`
    * `--output` - write to this file instead of standard output
    * `--color`, `--no-color` - style the text output or leave it plain
      (default: style it on a terminal, unless `NO_COLOR` is set or
      `--output` names a file)
    * `--all` - run every check, not only the default ones
    * `--only` - comma-separated check ids to run, such as `SC101,SC1002`
    * `--strict` - also report unverifiable findings
    * `--path` - a glob of Elixir sources, repeatable (default: the
      plugin's `paths`, else `lib` and `web`, also under `apps/*` in an
      umbrella)
    * `--js-path` - a JavaScript directory, repeatable (default: the
      plugin's `js_paths`, else `assets/js`)
    * `--no-compile` - do not compile; load the existing build as it is
    * `--config-file` - the Credo config to read (default `.credo.exs`)
    * `--config-name` - the config within it (default `default`)
    * `--baseline` - a baseline file whose findings are not reported
      (default `.soundcheck_baseline.exs` when it exists)
    * `--no-baseline` - report every finding
    * `--write-baseline` - record the current findings in the baseline file
      and exit 0. Entries of checks that did not run stay in the file. It
      analyzes the scope `.credo.exs` configures and cannot be combined
      with `--path` or `--js-path`, because a run over part of the project
      reports different findings for the files it covers. It refuses to
      write when any file did not parse or could not be read.

  Checks run with the parameters `.credo.exs` sets for them, as in
  `mix credo`, and the checks that file enables or disables are added to or
  removed from the defaults. `--only` and `--all` select checks regardless
  of the file.

  The `Soundcheck` plugin's `paths` and `js_paths` params set the files
  every run analyzes, in place of the defaults, for projects whose sources
  live elsewhere. `--path` and `--js-path` replace them for one run:

      plugins: [{Soundcheck, [paths: ["src/**/*.ex"], js_paths: ["assets/vendor/hooks"]]}]
  """

  use Mix.Task

  alias Soundcheck.Baseline
  alias Soundcheck.Cache
  alias Soundcheck.Checks
  alias Soundcheck.Config
  alias Soundcheck.Diagnostic
  alias Soundcheck.Output.JSON
  alias Soundcheck.Output.SARIF
  alias Soundcheck.Output.Text
  alias Soundcheck.Runner

  @switches [
    format: :string,
    output: :string,
    color: :boolean,
    all: :boolean,
    only: :string,
    strict: :boolean,
    path: :keep,
    js_path: :keep,
    compile: :boolean,
    baseline: :string,
    config_file: :string,
    config_name: :string,
    no_baseline: :boolean,
    write_baseline: :boolean
  ]

  @impl Mix.Task
  def run(argv) do
    opts = parse!(argv)

    # `compile --no-compile` still puts the project's and its deps' ebin
    # directories on the code path; skipping `compile` entirely would leave
    # every project module unloadable.
    Mix.Task.run("compile", if(Keyword.get(opts, :compile, true), do: [], else: ["--no-compile"]))

    {:ok, _started} = Application.ensure_all_started(:soundcheck)
    Cache.clear()

    config = config(opts)
    checks = checks(opts, config)
    paths = with [] <- Keyword.get_values(opts, :path), do: config.plugin[:paths]
    js_paths = with [] <- Keyword.get_values(opts, :js_path), do: config.plugin[:js_paths]

    # Runner and Graph own the path defaults; only paths the command line or
    # the plugin config name reach them.
    runner_opts =
      [
        checks: checks,
        check_params: Map.new(checks, &{&1, Config.params(config, &1)}),
        strict: Keyword.get(opts, :strict, false),
        baseline: baseline_path(opts)
      ]
      |> put_globs(:paths, paths)
      |> put_globs(:js_paths, js_paths)

    ensure_matched!(runner_opts)
    result = Runner.run(runner_opts)

    for file <- result.unparsable,
        do: Mix.shell().error("soundcheck: skipped #{file}: it does not parse")

    for file <- result.unreadable,
        do: Mix.shell().error("soundcheck: skipped #{file}: it cannot be read")

    if opts[:write_baseline] do
      # Checks read across files, so a file that is skipped changes the
      # findings of files that are not. A baseline written from such a run
      # drops entries that still apply and records findings that do not.
      if result.unparsable != [] or result.unreadable != [],
        do:
          Mix.raise(
            "soundcheck: baseline not written: fix the skipped files listed above and rerun"
          )

      write_baseline(result.diagnostics, opts, checks)
    else
      result.diagnostics
      |> render(Keyword.get(opts, :format, "text"), checks, color?(opts))
      |> write(opts[:output])

      case exit_status(result) do
        0 -> :ok
        status -> exit({:shutdown, status})
      end
    end
  end

  # An unquoted `--path lib/**/*.ex` reaches the task as one path and
  # many stray arguments; checking only the first would pass silently.
  #
  # Checks read across files, so leaving files out changes the findings of
  # the files left in, and of the templates and JavaScript they share. The
  # task cannot tell a `--path` or `--js-path` that names the whole project
  # from one that names part of it, so `--write-baseline` refuses both and
  # analyzes the scope `.credo.exs` configures.
  defp parse!(argv) do
    case OptionParser.parse!(argv, strict: @switches) do
      {opts, []} ->
        if opts[:write_baseline] && (opts[:path] || opts[:js_path]),
          do:
            Mix.raise(
              "soundcheck: baseline not written: checks read across files, so a baseline " <>
                "comes from the full configured scope; remove --path and --js-path, and " <>
                "set the Soundcheck plugin's paths and js_paths in .credo.exs if the " <>
                "defaults miss your sources"
            )

        opts

      {_opts, args} ->
        Mix.raise(
          "soundcheck: unexpected arguments #{inspect(args)}; " <>
            "quote --path globs and repeat --path for each one"
        )
    end
  end

  # A glob or directory that names nothing is most likely a typo, and the
  # run would pass while checking nothing. An empty `paths` would check no
  # Elixir; an empty `js_paths` is how a project without hooks opts out.
  defp ensure_matched!(runner_opts) do
    if runner_opts[:paths] == [],
      do:
        Mix.raise(
          "soundcheck: the Soundcheck plugin's paths is empty; " <>
            "list your Elixir globs or remove it to use the defaults"
        )

    case Runner.unmatched(runner_opts) do
      [] ->
        :ok

      [{:paths, glob} | _rest] ->
        Mix.raise("soundcheck: Elixir path #{inspect(glob)} matches no files")

      [{:js_paths, dir} | _rest] ->
        Mix.raise("soundcheck: JavaScript path #{inspect(dir)} has no .js, .ts, or .mjs files")
    end
  end

  # 2 when files went unchecked because they do not parse or cannot be
  # read, so CI can tell an incomplete run from one with findings; else 1
  # for a finding that is not unverifiable.
  defp exit_status(result) do
    cond do
      result.unparsable != [] or result.unreadable != [] -> 2
      Enum.any?(result.diagnostics, &(not Diagnostic.unverifiable?(&1))) -> 1
      true -> 0
    end
  end

  # Without `--config-file` and `--config-name`, a project with no
  # `.credo.exs`, or none named "default", runs with the defaults. A file or
  # name the command line gives must exist.
  defp config(opts) do
    file = Keyword.get(opts, :config_file, ".credo.exs")
    name = Keyword.get(opts, :config_name, "default")

    case Config.read(file, name) do
      {:ok, config} ->
        config

      {:error, :no_file} ->
        if opts[:config_file] || opts[:config_name],
          do: Mix.raise("soundcheck: config file #{inspect(file)} does not exist"),
          else: %Config{}

      {:error, :no_config} ->
        if opts[:config_name],
          do: Mix.raise("soundcheck: #{inspect(file)} has no config named #{inspect(name)}"),
          else: %Config{}
    end
  end

  # A run narrowed with `--only` rewrites only the entries of its checks.
  defp write_baseline(diagnostics, opts, checks) do
    path = opts[:baseline] || Baseline.default_path()
    kept = path |> Baseline.entries() |> Baseline.outside(Enum.map(checks, & &1.id()))
    File.write!(path, Baseline.render(diagnostics, kept))

    Mix.shell().info(
      "soundcheck: recorded #{length(diagnostics)} findings in #{path}" <>
        if(kept == [], do: "", else: ", kept #{length(kept)} from checks outside this run")
    )
  end

  # Writing a baseline must see every finding, so it ignores the old one.
  defp baseline_path(opts) do
    if !(opts[:no_baseline] || opts[:write_baseline]),
      do: opts[:baseline] || Baseline.default_path()
  end

  defp checks(opts, config) do
    all = Checks.all()

    cond do
      only = opts[:only] ->
        ids = only |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
        if ids == [], do: Mix.raise("soundcheck: --only names no check ids")
        selected = Enum.filter(all, &(&1.id() in ids))
        unknown = ids -- Enum.map(selected, & &1.id())
        if unknown != [], do: Mix.raise("Unknown check ids: #{Enum.join(unknown, ", ")}")
        selected

      opts[:all] ->
        all

      true ->
        Config.selected(config, Checks.defaults())
    end
  end

  defp put_globs(opts, _key, nil), do: opts
  defp put_globs(opts, key, globs), do: Keyword.put(opts, key, globs)

  defp render(diagnostics, "text", _checks, color?), do: Text.render(diagnostics, color: color?)

  defp render(diagnostics, "json", _checks, _color?), do: JSON.render(diagnostics) <> "\n"

  defp render(diagnostics, "sarif", checks, _color?),
    do: SARIF.render(diagnostics, checks) <> "\n"

  defp render(_diagnostics, format, _checks, _color?),
    do: Mix.raise("Unknown --format #{inspect(format)}; use text, json, or sarif")

  # `--color` and `--no-color` decide alone. Without them, colour needs a
  # terminal that takes ANSI escapes on standard output, no `--output` file,
  # and `NO_COLOR` unset or empty (https://no-color.org).
  defp color?(opts) do
    Keyword.get_lazy(opts, :color, fn ->
      is_nil(opts[:output]) and IO.ANSI.enabled?() and System.get_env("NO_COLOR", "") == ""
    end)
  end

  defp write(output, nil), do: Mix.shell().info(output)
  defp write(output, path), do: File.write!(path, output)
end
