defmodule Bench.Scenarios do
  @moduledoc """
  The benchmark groups: their jobs and their inputs per corpus size.

    * `e2e` - `Soundcheck.Runner.run/1` with every check, cold (cache cleared
      before each run) and warm (BEAM introspection memoized)
    * `stages` - each front-end stage over preloaded sources, without file
      reads in the timed function
    * `templates` - `Parser.parse/1` over real, corpus, and large template
      sets (see `Bench.Templates`)
    * `checks` - each check's `analyze/3` over a graph and links built once, with the
      cache cleared before each run so a check pays for the introspection it
      triggers
    * `credo` - a full in-process `mix credo` run with every soundcheck check
      enabled; without `--strict`, Credo skips the `:low`-priority ones. The
      run happens in a separate process, so Benchee's memory and
      reduction counts do not cover it

  Every job carries its own `before_each` hook. Benchee runs a global hook
  before every job's own hook, so a global cache clear would turn the warm
  job cold.
  """

  alias Credo.CLI.Output.Shell
  alias Soundcheck.Cache
  alias Soundcheck.Elixir.ModuleIndex
  alias Soundcheck.Elixir.Sigils
  alias Soundcheck.Graph
  alias Soundcheck.Graph.Input
  alias Soundcheck.Graph.Linker
  alias Soundcheck.Graph.Links
  alias Soundcheck.Heex.Parser
  alias Soundcheck.JS.Extractor
  alias Soundcheck.Runner

  @groups ~w(e2e stages templates checks credo)

  @doc "The group names, in run order."
  @spec groups() :: [String.t()]
  def groups, do: @groups

  @doc "The jobs of `group`, as a Benchee job map."
  @spec jobs(String.t()) :: map()
  def jobs("e2e") do
    %{
      "runner cold" => {&run_all/1, before_each: &clear/1},
      "runner warm" => &run_all/1
    }
  end

  def jobs("stages") do
    %{
      "input parse" => fn data ->
        Enum.map(data.sources, fn {file, source} -> Input.parse(file, source) end)
      end,
      "module index" => fn data ->
        Enum.map(data.inputs, &ModuleIndex.modules(&1.ast, &1.source, &1.file))
      end,
      "graph build" => fn data -> Graph.build(data.inputs, js_paths: [data.js_dir]) end,
      "graph build and link" => fn data ->
        data.inputs |> Graph.build(js_paths: [data.js_dir]) |> Linker.link(Links.all())
      end,
      "heex parse" => fn data -> Enum.map(data.heex, &Parser.parse/1) end,
      "js extract" => fn data ->
        Enum.map(data.js, fn {file, source} -> Extractor.extract(source, file: file) end)
      end
    }
  end

  def jobs("templates"),
    do: %{"heex parse" => fn data -> Enum.each(data.templates, &Parser.parse/1) end}

  def jobs("checks") do
    Map.new(all_rules(), fn rule ->
      params = params(rule)

      {job_name(rule),
       {fn {graph, links} -> rule.analyze(graph, links, params) end, before_each: &clear/1}}
    end)
  end

  def jobs("credo"), do: %{"credo suggest" => &run_credo/1}

  @doc "The Benchee inputs of `group` for `sizes`, smallest first."
  @spec inputs(String.t(), [atom()]) :: [{String.t(), term()}]
  def inputs("templates", _sizes), do: Bench.Templates.inputs()
  def inputs(group, sizes), do: Enum.map(sizes, &{Atom.to_string(&1), input(group, &1)})

  defp input("e2e", size), do: size

  defp input("stages", size) do
    sources = for file <- Path.wildcard(Bench.elixir_glob(size)), do: {file, File.read!(file)}
    inputs = for {file, source} <- sources, {:ok, input} <- [Input.parse(file, source)], do: input
    heex_files = Path.wildcard(Path.join(Bench.size_dir(size), "lib/**/*.heex"))
    sigils = for input <- inputs, sigil <- Sigils.find(input.ast), do: sigil.body

    js =
      for file <- Path.wildcard(Path.join(Bench.js_dir(size), "**/*.js")),
          do: {file, File.read!(file)}

    %{
      sources: sources,
      inputs: inputs,
      heex: Enum.map(heex_files, &File.read!/1) ++ sigils,
      js: js,
      js_dir: Bench.js_dir(size)
    }
  end

  defp input("checks", size) do
    inputs =
      for file <- Path.wildcard(Bench.elixir_glob(size)),
          {:ok, input} <- [Input.parse(file, File.read!(file))],
          do: input

    graph = Graph.build(inputs, js_paths: [Bench.js_dir(size)])
    {graph, Linker.link(graph, Links.all())}
  end

  defp input("credo", size) do
    {:ok, _apps} = Application.ensure_all_started(:credo)
    config = Path.join(System.tmp_dir!(), "soundcheck-bench-credo.exs")
    File.write!(config, credo_config())
    {Bench.size_dir(size), config}
  end

  defp run_all(size) do
    Runner.run([
      {:paths, [Bench.elixir_glob(size)]},
      {:js_paths, [Bench.js_dir(size)]},
      {rules_option(), all_rules()},
      {:baseline, nil}
    ])
  end

  # Both tools resolve paths from the current directory. Benchee runs jobs
  # serially, so changing the VM's working directory is safe.
  #
  # Each Credo run leaves linked servers holding the parsed corpus. Kill
  # their parent after each iteration so later runs do not inherit that
  # memory cost.
  defp run_credo({dir, config}) do
    parent = self()
    ref = make_ref()

    {pid, monitor} =
      spawn_monitor(fn ->
        File.cd!(dir, fn ->
          Shell.suppress_output(fn ->
            Credo.run(["--config-file", config, "--mute-exit-status", "--format", "oneline"])
          end)
        end)

        send(parent, {ref, :done})
        Process.sleep(:infinity)
      end)

    receive do
      {^ref, :done} -> :ok
      {:DOWN, ^monitor, :process, ^pid, reason} -> exit(reason)
    end

    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^monitor, :process, ^pid, _reason} -> :ok
    end
  end

  # The checks come from the soundcheck under test, so the config enables
  # exactly the checks that commit ships.
  defp credo_config do
    checks = Enum.map(all_rules(), &{credo_check(&1), []})

    inspect(
      %{
        configs: [
          %{
            name: "default",
            files: %{included: ["lib/"]},
            plugins: [{Soundcheck, [js_paths: ["assets/js"]]}],
            checks: %{enabled: checks}
          }
        ]
      },
      limit: :infinity
    )
  end

  # `SOUNDCHECK_PATH` can point at a checkout from before the rule catalog,
  # whose checks were their own Credo checks and lived in
  # `Soundcheck.Checks`. Pick whichever API the checkout has, so one
  # harness benchmarks both. `apply/3` keeps either checkout compiling
  # without undefined-function warnings.
  defp catalog? do
    Code.ensure_loaded?(Soundcheck.Rules) and
      function_exported?(Soundcheck.Rules, :credo_check, 1)
  end

  defp all_rules do
    if catalog?(), do: apply(Soundcheck.Rules, :all, []), else: apply(Soundcheck.Checks, :all, [])
  end

  # Resolve params as both entry points do: since the catalog, SC0001 reads
  # the rule selectors that resolution adds.
  defp params(rule),
    do: if(catalog?(), do: Soundcheck.Rule.Config.resolve(rule, []), else: rule.param_defaults())

  defp rules_option, do: if(catalog?(), do: :rules, else: :checks)

  defp credo_check(rule),
    do: if(catalog?(), do: apply(Soundcheck.Rules, :credo_check, [rule]), else: rule)

  # Name jobs by the Credo check so saved results compare across the
  # catalog change.
  defp job_name(rule),
    do: rule |> credo_check() |> inspect() |> String.replace_prefix("Soundcheck.Check.", "")

  defp clear(input) do
    Cache.clear()
    input
  end
end
