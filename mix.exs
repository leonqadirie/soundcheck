defmodule Soundcheck.MixProject do
  use Mix.Project

  @version "0.6.1"
  @description "A LiveView-aware Credo plugin that checks contracts between callbacks, HEEx templates, and JS hooks"

  def project do
    [
      app: :soundcheck,
      version: @version,
      description: @description,
      # Elixir 1.18 introduced the JSON module that both report encoders
      # need.
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      build_path: build_path(),
      aliases: aliases(),
      elixirc_paths: elixirc_paths(Mix.env()),
      test_ignore_filters: [~r{^test/integration/fixtures/}],
      test_coverage: test_coverage(),
      deps: deps(),
      hex: [cooldown: "1d"],
      dialyzer: dialyzer(),
      package: package(),
      docs: docs(),
      source_url: "https://github.com/leonqadirie/soundcheck",
      homepage_url: "https://github.com/leonqadirie/soundcheck"
    ]
  end

  # `mix fuzz` needs only the test dependencies.
  def cli, do: [preferred_envs: [fuzz: :test]]

  def application do
    [extra_applications: [:logger, :crypto, :eex], mod: {Soundcheck.Application, []}]
  end

  defp aliases do
    [
      lint: [
        "compile",
        "format --check-formatted",
        "credo",
        "lint.no_emdash",
        "lint.readme_checks",
        "lint.reach",
        "xref graph --format cycles --fail-above 0",
        "dialyzer",
        "docs --warnings-as-errors"
      ]
    ]
  end

  # `mix fuzz` runs the target in a worker that instruments every project
  # module, and instrumenting needs debug info, which several test fixtures
  # omit on purpose. Fuzz targets need no fixtures, so workers leave out
  # test/support/fixtures and build into their own directory so normal test
  # builds stay intact.
  defp fuzz_worker?, do: System.get_env("EX_FUZZ_WORKER") != nil

  defp build_path, do: if(fuzz_worker?(), do: "_build/fuzz", else: "_build")

  defp elixirc_paths(:dev), do: ["lib", "dev"]

  defp elixirc_paths(:test) do
    if fuzz_worker?(),
      do: ["lib" | Path.wildcard("test/support/*.ex")],
      else: ["lib", "test/support"]
  end

  defp elixirc_paths(_), do: ["lib"]

  # Keep newer lint tools out of the test environment so tests run on the
  # oldest supported Elixir. Installer tests still need Quokka because they
  # format code with this project's plugins.
  defp deps do
    [
      {:boxart, "~> 0.3", only: :dev, runtime: false},
      {:credo, "~> 1.7", runtime: false},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false},
      {:ex_dna, "~> 1.5", only: :dev, runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},
      # Fuzz targets replay their seeds under `mix test`; `mix fuzz` fuzzes.
      {:ex_fuzz, "~> 0.2.2", only: [:dev, :test]},
      {:ex_slop, "~> 0.4", only: :dev, runtime: false},
      {:igniter, "~> 0.8", optional: true, runtime: false},
      # Differential tests compare soundcheck's HEEx parser against LiveView's.
      {:phoenix_live_view, "~> 1.2", only: :test},
      {:quokka, "~> 2.13", only: [:dev, :test], runtime: false},
      {:reach, "~> 2.8", only: :dev, runtime: false},
      {:simple_sat, "~> 0.1", only: :dev, runtime: false},
      {:stream_data, "~> 1.3", only: [:dev, :test], runtime: false}
    ]
  end

  # Exclude compiled fixtures and test helpers from coverage. They supply
  # inputs rather than package code.
  defp test_coverage do
    [
      ignore_modules: [
        ~r/^SoundcheckFixtures\./,
        Soundcheck.CacheHint,
        Soundcheck.CheckCase,
        Soundcheck.HeexCase
      ],
      summary: [threshold: 90]
    ]
  end

  # Cache PLTs under priv/plts. Include tools and optional dependencies that
  # Mix omits from the application's runtime dependency list.
  defp dialyzer do
    [
      plt_local_path: "priv/plts",
      plt_core_path: "priv/plts",
      plt_add_apps: [:mix, :eex, :credo, :igniter, :sourceror, :reach],
      flags: [:error_handling, :extra_return, :missing_return],
      ignore_warnings: ".dialyzer_ignore.exs",
      list_unused_filters: true
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      files: ~w(lib .formatter.exs mix.exs README* LICENSE* CHANGELOG* usage-rules.md),
      links: %{"GitHub" => "https://github.com/leonqadirie/soundcheck"}
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      extras: ["README.md", "CHANGELOG.md", "LICENSE"],
      filter_modules: &public_module?/2
    ]
  end

  # Keep the dev tasks' module docs for `mix help` but omit those tasks from
  # HexDocs.
  defp public_module?(module, _metadata),
    do: not match?(["Mix", "Tasks", "Lint" | _], Module.split(module))
end
