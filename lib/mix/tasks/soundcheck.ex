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
  went unchecked: Elixir files that do not parse, and Elixir, template and
  JavaScript files that cannot be read. It names each skipped file.

  With `--format json` or `sarif`, compiler output for the project goes to
  standard error, so that standard output holds only the report. Mix builds
  changed dependencies before the task starts and reports that on standard
  output; use `--output` when a run may follow a dependency change.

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
    * `--only` - comma-separated check ids to run, such as `SC0101,SC1002`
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
  of the file. A check's `excluded_paths` hides findings only when
  `.credo.exs` sets it: unlike under Credo, it does not default to the
  test directories, and the plugin's `graph_excluded_paths` does not apply.

  The `Soundcheck` plugin's `paths` and `js_paths` params set the files
  every run analyzes, in place of the defaults, for projects whose sources
  live elsewhere. `--path` and `--js-path` replace them for one run:

      plugins: [{Soundcheck, [paths: ["src/**/*.ex"], js_paths: ["assets/vendor/hooks"]]}]
  """

  use Mix.Task

  alias Soundcheck.Baseline
  alias Soundcheck.Cache
  alias Soundcheck.Config
  alias Soundcheck.Diagnostic
  alias Soundcheck.Output.JSON
  alias Soundcheck.Output.SARIF
  alias Soundcheck.Output.Text
  alias Soundcheck.Plan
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

    compile(opts)

    {:ok, _started} = Application.ensure_all_started(:soundcheck)
    Cache.clear()

    plan = plan!(config(opts), opts)
    ensure_matched!(plan)
    result = Runner.run(plan)

    for file <- result.unparsable,
        do: Mix.shell().error("soundcheck: skipped #{file}: it does not parse")

    for file <- result.unreadable,
        do: Mix.shell().error("soundcheck: skipped #{file}: it cannot be read")

    if plan.write_baseline do
      # A skipped file can change findings elsewhere. Never replace the
      # baseline with partial results.
      if result.unparsable != [] or result.unreadable != [],
        do:
          Mix.raise(
            "soundcheck: baseline not written: fix the skipped files listed above and rerun"
          )

      write_baseline(result.diagnostics, plan)
    else
      result.diagnostics
      |> render(Keyword.get(opts, :format, "text"), plan.rules, color?(opts))
      |> write(opts[:output])

      case exit_status(result) do
        0 -> :ok
        status -> exit({:shutdown, status})
      end
    end
  end

  # Even `--no-compile` needs Mix to put the project and its dependencies
  # on the code path.
  #
  # Compiler processes inherit the group leader, so replacing it sends every
  # line they print to standard error and leaves the report on its own.
  defp compile(opts) do
    args = if Keyword.get(opts, :compile, true), do: [], else: ["--no-compile"]
    leader = Process.group_leader()

    if opts[:format] in ["json", "sarif"] and is_nil(opts[:output]),
      do: Process.group_leader(self(), Process.whereis(:standard_error))

    try do
      Mix.Task.run("compile", args)
    after
      Process.group_leader(self(), leader)
    end
  end

  # Shell expansion can turn one glob into several arguments. Reject
  # leftovers rather than silently checking only the first file.
  #
  # Only the configured scope defines a complete project. Neither path flag
  # tells us whether the caller left out files.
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

  # An empty Elixir scope would pass without checking anything. Projects
  # without hooks can opt out with `js_paths: []`.
  defp ensure_matched!(plan) do
    if plan.paths == [],
      do:
        Mix.raise(
          "soundcheck: the Soundcheck plugin's paths is empty; " <>
            "list your Elixir globs or remove it to use the defaults"
        )

    case Runner.unmatched(plan) do
      [] ->
        :ok

      [{:paths, glob} | _rest] ->
        Mix.raise("soundcheck: Elixir path #{inspect(glob)} matches no files")

      [{:js_paths, dir} | _rest] ->
        Mix.raise("soundcheck: JavaScript path #{inspect(dir)} has no .js, .ts, or .mjs files")
    end
  end

  # Give skipped files priority so CI can distinguish incomplete runs from
  # complete runs with findings.
  defp exit_status(result) do
    cond do
      result.unparsable != [] or result.unreadable != [] -> 2
      Enum.any?(result.diagnostics, &(not Diagnostic.unverifiable?(&1))) -> 1
      true -> 0
    end
  end

  # Fall back to defaults only for implicit config choices. A typo in an
  # explicit file or name must fail.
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

  # The diagnostics carry the fingerprints `Soundcheck.Reporting` computed
  # before `excluded_paths` hid any finding, so Credo matches them.
  defp write_baseline(diagnostics, %Plan{write_baseline: path, rules: rules}) do
    kept = path |> Baseline.entries() |> Baseline.outside(Enum.map(rules, & &1.id()))
    File.write!(path, Baseline.render(diagnostics, kept))

    Mix.shell().info(
      "soundcheck: recorded #{length(diagnostics)} findings in #{path}" <>
        if(kept == [], do: "", else: ", kept #{length(kept)} from checks outside this run")
    )
  end

  defp plan!(config, opts) do
    cli = [
      only: only_ids(opts[:only]),
      all: opts[:all],
      strict: Keyword.get(opts, :strict, false),
      paths: Keyword.get_values(opts, :path),
      js_paths: Keyword.get_values(opts, :js_path),
      baseline: opts[:baseline],
      no_baseline: opts[:no_baseline],
      write_baseline: opts[:write_baseline]
    ]

    case Plan.resolve(config, cli) do
      {:ok, plan} -> plan
      {:error, {:unknown_checks, ids}} -> Mix.raise("Unknown check ids: #{Enum.join(ids, ", ")}")
    end
  end

  defp only_ids(nil), do: nil

  defp only_ids(only) do
    only
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> case do
      [] -> Mix.raise("soundcheck: --only names no check ids")
      ids -> ids
    end
  end

  defp render(diagnostics, "text", _rules, color?), do: Text.render(diagnostics, color: color?)

  defp render(diagnostics, "json", _rules, _color?), do: JSON.render(diagnostics) <> "\n"

  defp render(diagnostics, "sarif", rules, _color?), do: SARIF.render(diagnostics, rules) <> "\n"

  defp render(_diagnostics, format, _rules, _color?),
    do: Mix.raise("Unknown --format #{inspect(format)}; use text, json, or sarif")

  # Explicit color flags override both redirection and NO_COLOR
  # (https://no-color.org).
  defp color?(opts) do
    Keyword.get_lazy(opts, :color, fn ->
      is_nil(opts[:output]) and IO.ANSI.enabled?() and System.get_env("NO_COLOR", "") == ""
    end)
  end

  defp write(output, nil), do: Mix.shell().info(output)
  defp write(output, path), do: File.write!(path, output)
end
