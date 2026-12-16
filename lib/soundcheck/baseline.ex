defmodule Soundcheck.Baseline do
  @moduledoc false
  # Fingerprints use the rule, relative path, message and ordinal among
  # identical findings. Omitting line numbers keeps unrelated edits from
  # invalidating the baseline.
  #
  # A write needs the full configured scope because omitted files can change
  # findings elsewhere. Keep entries for checks that did not run.

  alias Soundcheck.Diagnostic

  @default_path ".soundcheck_baseline.exs"

  @type entry :: {String.t(), Path.t(), String.t()}

  @doc "The default baseline path."
  @spec default_path() :: Path.t()
  def default_path, do: @default_path

  @doc "Sets the fingerprint of every diagnostic."
  @spec fingerprint([Diagnostic.t()]) :: [Diagnostic.t()]
  def fingerprint(diagnostics) do
    {fingerprinted, _seen} =
      diagnostics
      |> Enum.sort_by(&{&1.primary.file, &1.primary.start})
      |> Enum.map_reduce(%{}, fn diagnostic, seen ->
        key = {diagnostic.id, relative(diagnostic.primary.file), diagnostic.message}
        ordinal = Map.get(seen, key, 0)
        {%{diagnostic | fingerprint: hash(key, ordinal)}, Map.put(seen, key, ordinal + 1)}
      end)

    fingerprinted
  end

  @doc """
  Loads the baseline at `path` as a set of fingerprints. A missing file is
  an empty baseline; a malformed one raises.
  """
  @spec load(Path.t()) :: MapSet.t(String.t())
  def load(path \\ @default_path),
    do: path |> entries() |> MapSet.new(fn {_id, _file, fingerprint} -> fingerprint end)

  @doc """
  Reads the entries of the baseline at `path`. A missing file has none; a
  malformed one raises.

  The file is parsed, never evaluated: anything other than a literal list
  of `{id, file, fingerprint}` string tuples is malformed.
  """
  @spec entries(Path.t()) :: [entry()]
  def entries(path) do
    if File.regular?(path), do: parse!(File.read!(path), path), else: []
  end

  defp parse!(source, path) do
    with {:ok, ast} <- Code.string_to_quoted(source),
         true <- is_list(ast) and Enum.all?(ast, &entry?/1) do
      for {:{}, _meta, [id, file, fingerprint]} <- ast, do: {id, file, fingerprint}
    else
      _malformed ->
        raise ArgumentError,
              "malformed baseline #{path}: expected a list of {id, file, fingerprint} " <>
                "string tuples; regenerate it with `mix soundcheck --write-baseline`"
    end
  end

  defp entry?({:{}, _meta, [id, file, fingerprint]}),
    do: is_binary(id) and is_binary(file) and is_binary(fingerprint)

  defp entry?(_ast), do: false

  @doc "The `entries` a run could not have reproduced: those whose rule id is not in `ids`."
  @spec outside([entry()], [String.t()]) :: [entry()]
  def outside(entries, ids),
    do: Enum.reject(entries, fn {id, _file, _fingerprint} -> id in ids end)

  @doc """
  Fingerprints `diagnostics` and drops those whose fingerprint is in
  `baseline`. The rest keep their fingerprints, even with an empty
  baseline, so a baseline written from a subset of them records the
  ordinals of the full set.
  """
  @spec reject([Diagnostic.t()], MapSet.t(String.t())) :: [Diagnostic.t()]
  def reject(diagnostics, baseline) do
    diagnostics
    |> fingerprint()
    |> Enum.reject(&MapSet.member?(baseline, &1.fingerprint))
  end

  @doc """
  Renders the baseline file contents that record `diagnostics`, plus the
  `kept` entries of an earlier baseline. Diagnostics that all carry
  fingerprints keep them: `reject/2` computed them before
  `excluded_paths` hid any finding. Otherwise `render/2` fingerprints the
  list itself.
  """
  @spec render([Diagnostic.t()], [entry()]) :: String.t()
  def render(diagnostics, kept \\ []) do
    diagnostics =
      if Enum.all?(diagnostics, & &1.fingerprint),
        do: diagnostics,
        else: fingerprint(diagnostics)

    entries =
      diagnostics
      |> Enum.map(&{&1.id, relative(&1.primary.file), &1.fingerprint})
      |> Enum.concat(kept)
      |> Enum.uniq()
      |> Enum.sort()

    """
    # soundcheck baseline: findings recorded here are not reported.
    # Regenerate with `mix soundcheck --write-baseline`.
    #{inspect(entries, pretty: true, limit: :infinity, printable_limit: :infinity)}
    """
  end

  defp hash({id, file, message}, ordinal) do
    :crypto.hash(:sha256, Enum.join([id, file, message, ordinal], <<0>>))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  defp relative(file), do: Path.relative_to_cwd(file)
end
