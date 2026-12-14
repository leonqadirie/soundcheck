defmodule Soundcheck.Graph.JS do
  @moduledoc false

  alias Soundcheck.Graph.Load
  alias Soundcheck.JS.Extractor

  @doc "Extracts each JavaScript source once, keeping its first path when roots overlap."
  @spec load([Path.t()]) :: {[Extractor.Facts.t()], [Path.t()]}
  def load(paths) do
    paths
    |> Enum.flat_map(&files/1)
    |> Enum.uniq_by(&Path.expand/1)
    |> Load.files(fn file, source -> [Extractor.extract(source, file: file)] end)
  end

  @doc """
  Lists the JavaScript sources under `root` that a graph reads. Skips
  `node_modules` and `vendor` directories inside `root`, but not the ones
  above it, so an explicitly listed root such as `assets/vendor/hooks` is
  still scanned.
  """
  @spec files(Path.t()) :: [Path.t()]
  def files(root) do
    expanded_root = Path.expand(root)

    root
    |> Path.join("**/*.{js,ts,mjs}")
    |> Path.wildcard()
    |> Enum.reject(fn file ->
      file
      |> Path.expand()
      |> Path.relative_to(expanded_root)
      |> Path.dirname()
      |> Path.split()
      |> Enum.any?(&(&1 in ["node_modules", "vendor"]))
    end)
  end
end
