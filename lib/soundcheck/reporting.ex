defmodule Soundcheck.Reporting do
  @moduledoc false
  # The reporting policy both entry points apply to `Rule.run/4` output,
  # which has already dropped duplicates and, outside strict mode,
  # unverifiable findings. Order matters:
  #
  #   1. Suppression comments drop findings first: a fingerprint counts a
  #      finding's position among identical findings in its file, and a
  #      baseline records that count without the suppressed ones.
  #   2. Every remaining finding gets its fingerprint, and the baseline
  #      drops the recorded ones.
  #   3. `excluded_paths` hides findings last, so exclusions never shift
  #      the ordinals of the findings that stay. A baseline written from
  #      the visible findings keeps the fingerprints from step 2.
  #
  # Credo then keeps the findings filed under its source files; the
  # standalone runner keeps them all.

  alias Soundcheck.Baseline
  alias Soundcheck.Diagnostic
  alias Soundcheck.PathFilter
  alias Soundcheck.Suppression

  @doc """
  Applies the reporting policy to `diagnostics`. Options:

    * `:baseline` - fingerprints to drop (default: none)
    * `:directives` - returns a file's suppression directives (default
      `Soundcheck.Suppression.file_directives/1`); it runs once per file
      the diagnostics name
    * `:excluded_paths` - a map from rule module to the paths its findings
      are hidden in; a rule without an entry hides none (default `%{}`)
  """
  @spec report([Diagnostic.t()], keyword()) :: [Diagnostic.t()]
  def report(diagnostics, opts \\ []) do
    opts =
      Keyword.validate!(opts,
        baseline: MapSet.new(),
        directives: &Suppression.file_directives/1,
        excluded_paths: %{}
      )

    excluded_paths = Keyword.fetch!(opts, :excluded_paths)

    diagnostics
    |> Suppression.reject(Keyword.fetch!(opts, :directives))
    |> Baseline.reject(Keyword.fetch!(opts, :baseline))
    |> Enum.reject(&excluded?(&1, Map.get(excluded_paths, &1.rule, [])))
  end

  @doc """
  Returns `true` when `excluded_paths` covers the file `diagnostic` is
  reported in: its anchor's file, or its primary file without an anchor.
  Regexes and relative string entries match that file relative to the
  working directory, so `"lib/legacy"` and `~r"^lib/"` apply whether a
  glob or JavaScript root named the file relatively or absolutely. An
  absolute string entry matches the absolute file. Relative entries never
  see the absolute file, whatever spelling the graph holds: `"test"` would
  otherwise match every file of a project checked out under a `test`
  directory.
  """
  @spec excluded?(Diagnostic.t(), [Regex.t() | String.t()]) :: boolean()
  def excluded?(_diagnostic, []), do: false

  def excluded?(%Diagnostic{} = diagnostic, excluded_paths) do
    file = (diagnostic.anchor || diagnostic.primary).file
    {absolute, relative} = Enum.split_with(excluded_paths, &absolute?/1)

    PathFilter.excluded?(Path.relative_to_cwd(file), relative) or
      PathFilter.excluded?(Path.expand(file), absolute)
  end

  defp absolute?(entry), do: is_binary(entry) and Path.type(entry) == :absolute

  @doc """
  The filename Credo files an issue under: its anchor's file, or, without
  an anchor, its primary file relative to the working directory.
  """
  @spec file(Diagnostic.t()) :: Path.t()
  def file(%Diagnostic{anchor: nil, primary: primary}), do: Path.relative_to_cwd(primary.file)
  def file(%Diagnostic{anchor: anchor}), do: anchor.file
end
