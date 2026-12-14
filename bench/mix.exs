defmodule Bench.MixProject do
  use Mix.Project

  # Compile the corpus as a host app so Soundcheck can inspect its modules
  # in the same VM.
  def project do
    [
      app: :bench,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: ["lib", "corpus"],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger]]

  # SOUNDCHECK_PATH points the benchmarks at another checkout, for example a
  # worktree of the base commit.
  defp deps do
    [
      {:soundcheck, path: System.get_env("SOUNDCHECK_PATH", "..")},
      {:benchee, "~> 1.3"},
      {:jason, "~> 1.4"},
      # Pin LiveView so both sides of a comparison see the same metadata.
      {:phoenix_live_view, "1.2.12"}
    ]
  end
end
