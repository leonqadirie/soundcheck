defmodule Soundcheck.Plan do
  @moduledoc false
  # What a standalone run does, resolved once from `.credo.exs` and the
  # command line: the rules, their params, the links they need, the
  # source roots and the baseline files. The Mix task parses arguments,
  # reports errors and does the IO; `Soundcheck.Runner` executes the plan.
  # Under Credo, Credo selects the checks and passes their params, so this
  # module serves only the standalone task.

  alias Soundcheck.Baseline
  alias Soundcheck.Config
  alias Soundcheck.Rule
  alias Soundcheck.Rules

  @enforce_keys [:rules, :params, :needs]
  defstruct [:rules, :params, :needs, :paths, :js_paths, :baseline, :write_baseline]

  @type t :: %__MODULE__{
          rules: [module()],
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
    * `:rules` - rule modules to run (default `Soundcheck.Rules.defaults/0`)
    * `:rule_params` - a map from rule module to params that override its
      defaults (default `%{}`)
    * `:strict` - enable strict mode for every rule; `false` keeps each
      rule's setting (default `false`)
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
        rules: Rules.defaults(),
        rule_params: %{},
        strict: false,
        baseline: Baseline.default_path()
      )

    rules = Keyword.fetch!(opts, :rules)
    overrides = Keyword.fetch!(opts, :rule_params)
    strict? = Keyword.fetch!(opts, :strict)

    %__MODULE__{
      rules: rules,
      params: Map.new(rules, &{&1, params(&1, Map.get(overrides, &1, []), strict?)}),
      needs: Rule.needs(rules),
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
    with {:ok, rules} <- select(config, cli) do
      baseline = cli[:baseline] || Baseline.default_path()

      plan =
        new(
          paths: globs(cli[:paths], config.plugin[:paths]),
          js_paths: globs(cli[:js_paths], config.plugin[:js_paths]),
          rules: rules,
          rule_params: Map.new(rules, &{&1, Config.params(config, &1)}),
          strict: Keyword.get(cli, :strict, false),
          # Writing a baseline must see every finding, so it ignores the old one.
          baseline: if(!(cli[:no_baseline] || cli[:write_baseline]), do: baseline)
        )

      {:ok, %{plan | write_baseline: if(cli[:write_baseline], do: baseline)}}
    end
  end

  defp select(config, cli) do
    cond do
      ids = cli[:only] ->
        case Rules.fetch_ids(ids) do
          {selected, []} -> {:ok, selected}
          {_selected, unknown} -> {:error, {:unknown_checks, unknown}}
        end

      cli[:all] ->
        {:ok, Rules.all()}

      true ->
        {:ok, Config.selected(config, Rules.defaults())}
    end
  end

  defp globs(cli, configured) when cli in [nil, []], do: configured
  defp globs(cli, _configured), do: cli

  defp params(rule, overrides, strict?),
    do: Rule.Config.resolve(rule, Keyword.put_new(overrides, :excluded_paths, []), strict?)
end
