defmodule Soundcheck.Graph.Input do
  @moduledoc false

  alias Soundcheck.Graph.Load

  @enforce_keys [:file, :source, :ast]
  defstruct [:file, :source, :ast]

  @type t :: %__MODULE__{file: Path.t(), source: String.t(), ast: Macro.t()}

  @default_globs ["{lib,web}/**/*.ex", "apps/*/{lib,web}/**/*.ex"]

  @doc """
  The globs of the Elixir sources a graph is built from when nothing
  names them: `mix soundcheck` without `--path` or the plugin's `paths`,
  and checks that run without the plugin.
  """
  @spec default_globs() :: [String.t()]
  def default_globs, do: @default_globs

  @doc """
  Reads and parses, in parallel, every file the `globs` match. Returns the
  inputs in path order, the paths of the files that do not parse, and the
  paths that cannot be read. A file that several globs match, such as a
  relative and an absolute one, is read once, under the first path that
  names it.
  """
  @spec load([String.t()]) :: {[t()], unparsable :: [Path.t()], unreadable :: [Path.t()]}
  def load(globs) do
    globs
    |> Enum.flat_map(&Path.wildcard/1)
    |> Enum.uniq_by(&Path.expand/1)
    |> Enum.sort()
    |> Load.files(&[{&1, parse(&1, &2)}])
    |> then(fn {parsed, unreadable} ->
      inputs = for {_file, {:ok, input}} <- parsed, do: input
      unparsable = for {file, :error} <- parsed, do: file
      {inputs, unparsable, unreadable}
    end)
  end

  @doc """
  Parses `source` the way Credo does (`columns: true, token_metadata: true`),
  or returns `:error` when it does not parse.
  """
  @spec parse(Path.t(), String.t()) :: {:ok, t()} | :error
  def parse(file, source) do
    case Code.string_to_quoted(source, columns: true, token_metadata: true, emit_warnings: false) do
      {:ok, ast} -> {:ok, %__MODULE__{file: file, source: source, ast: ast}}
      {:error, _reason} -> :error
    end
  end
end
