defmodule Soundcheck.Plan do
  @moduledoc false
  # What a standalone run does, resolved once from `.credo.exs` and the
  # command line: the checks, their params, the links they need, the
  # source roots and the baseline files. The Mix task parses arguments,
  # reports errors and does the IO; `Soundcheck.Runner` executes the plan.
  # Under Credo, Credo selects the checks and passes their params, so this
  # module serves only the standalone task.

  alias Soundcheck.Baseline
  alias Soundcheck.Checks
  alias Soundcheck.Config
  alias Soundcheck.Rule

  @enforce_keys [:checks, :params, :needs]
  defstruct [:checks, :params, :needs, :paths, :js_paths, :baseline, :write_baseline]

  @type t :: %__MODULE__{
          checks: [module()],
          params: %{module() => keyword()},
          needs: [Soundcheck.Graph.Links.link()],
          paths: [String.t()] | nil,
          js_paths: [String.t()] | nil,
          baseline: Path.t() | nil,
          write_baseline: Path.t() | nil
        }

  @doc """
  Builds a plan from `Soundcheck.Runner.run/1` options:

    * `:paths` - globs of Elixir sources, or `nil` for
      `Soundcheck.Graph.Input.default_globs/0` (default `nil`)
    * `:js_paths` - JavaScript directories, or `nil` for
      `Soundcheck.Graph.build/2`'s default (default `nil`)
    * `:checks` - check modules to run (default `Soundcheck.Checks.defaults/0`)
    * `:check_params` - a map from check module to params that override its
      defaults (default `%{}`)
    * `:strict` - enable strict mode for every check; `false` keeps each
      check's setting (default `false`)
    * `:baseline` - a baseline file whose findings are dropped, or `nil`
      (default `Soundcheck.Baseline.default_path/0`)

  A check's `excluded_paths` defaults to `[]` here, unlike under Credo:
  explicit `--path` globs and custom roots under `test/` report there.
  Only an explicitly configured `excluded_paths` hides findings.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    opts =
      Keyword.validate!(opts,
        paths: nil,
        js_paths: nil,
        checks: Checks.defaults(),
        check_params: %{},
        strict: false,
        baseline: Baseline.default_path()
      )

    checks = Keyword.fetch!(opts, :checks)
    overrides = Keyword.fetch!(opts, :check_params)
    strict? = Keyword.fetch!(opts, :strict)

    %__MODULE__{
      checks: checks,
      params: Map.new(checks, &{&1, params(&1, Map.get(overrides, &1, []), strict?)}),
      needs: Rule.needs(checks),
      paths: Keyword.fetch!(opts, :paths),
      js_paths: Keyword.fetch!(opts, :js_paths),
      baseline: Keyword.fetch!(opts, :baseline)
    }
  end

  @doc """
  Resolves the plan for `config` and the command-line options `cli`:

    * `:only` - check ids to run, whatever `config` and `:all` select
    * `:all` - run every check
    * `:strict` - enable strict mode for every check
    * `:paths`, `:js_paths` - replace the plugin's `paths` and `js_paths`
      when non-empty
    * `:baseline` - the baseline file to read and write (default
      `Soundcheck.Baseline.default_path/0`)
    * `:no_baseline` - read no baseline
    * `:write_baseline` - record the findings instead of reporting them;
      the run reads no baseline

  Checks run with the params `config` sets for them, whichever option
  selected them. Returns `{:error, {:unknown_checks, ids}}` when `:only`
  names ids no check has.
  """
  @spec resolve(Config.t(), keyword()) :: {:ok, t()} | {:error, {:unknown_checks, [String.t()]}}
  def resolve(%Config{} = config, cli) do
    with {:ok, checks} <- select(config, cli) do
      baseline = cli[:baseline] || Baseline.default_path()

      plan =
        new(
          paths: globs(cli[:paths], config.plugin[:paths]),
          js_paths: globs(cli[:js_paths], config.plugin[:js_paths]),
          checks: checks,
          check_params: Map.new(checks, &{&1, Config.params(config, &1)}),
          strict: Keyword.get(cli, :strict, false),
          # Writing a baseline must see every finding, so it ignores the old one.
          baseline: if(!(cli[:no_baseline] || cli[:write_baseline]), do: baseline)
        )

      {:ok, %{plan | write_baseline: if(cli[:write_baseline], do: baseline)}}
    end
  end

  defp select(config, cli) do
    all = Checks.all()

    cond do
      ids = cli[:only] ->
        selected = Enum.filter(all, &(&1.id() in ids))

        case ids -- Enum.map(selected, & &1.id()) do
          [] -> {:ok, selected}
          unknown -> {:error, {:unknown_checks, unknown}}
        end

      cli[:all] ->
        {:ok, all}

      true ->
        {:ok, Config.selected(config, Checks.defaults())}
    end
  end

  defp globs(cli, configured) when cli in [nil, []], do: configured
  defp globs(cli, _configured), do: cli

  defp params(check, overrides, strict?),
    do: Rule.Config.resolve(check, Keyword.put_new(overrides, :excluded_paths, []), strict?)
end
